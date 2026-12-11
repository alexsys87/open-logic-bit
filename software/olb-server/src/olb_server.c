/*
 * olb-server - network access to the open-logic-bit capture core on Zynq
 *
 * Runs on the board. Exposes the register file of logic_analyzer_axi
 * and the DDR capture buffer over TCP to the libsigrok "olb-zynq"
 * driver (PulseView / sigrok-cli on a PC, or on the board itself via
 * 127.0.0.1). Protocol: olb_proto.h, docs/PROTOCOL.md.
 *
 * Safety: the client never handles physical addresses. BASE / END /
 * CURRENT are translated to offsets inside the reserved buffer, writes
 * outside it are rejected, so a client cannot make the PL write to
 * arbitrary memory.
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#include <arpa/inet.h>
#include <errno.h>
#include <getopt.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include "olb_backend.h"
#include "olb_proto.h"

#ifndef OLB_SERVER_VERSION
#define OLB_SERVER_VERSION "1.0"
#endif

#define DEF_REG_BASE    0x43c00000u
#define DEF_BUF_BASE    0x1f000000u
#define DEF_BUF_SIZE    0x01000000u
#define DEF_SAMPLE_HZ   100000000u

static struct olb_config cfg = {
	.reg_base    = DEF_REG_BASE,
	.buf_base    = DEF_BUF_BASE,
	.buf_size    = DEF_BUF_SIZE,
	.sample_hz   = DEF_SAMPLE_HZ,
	.pl_check    = 1,
	.afi32       = -1,
	.sim_cycles  = 2000,
	.sim_pattern = "counter",
};

static struct olb_backend *be;
static int verbose;

static uint8_t xfer_buf[OLB_MAX_READ + 8];

/*-----------------------------------------------------------------
 * Helpers
 *-----------------------------------------------------------------*/
static void logmsg(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	fprintf(stderr, "olb-server: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
}

static uint32_t get_le32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void put_le32(uint8_t *p, uint32_t v)
{
	p[0] = (uint8_t)v;
	p[1] = (uint8_t)(v >> 8);
	p[2] = (uint8_t)(v >> 16);
	p[3] = (uint8_t)(v >> 24);
}

static int recv_all(int fd, uint8_t *buf, size_t len)
{
	while (len) {
		ssize_t n = recv(fd, buf, len, 0);
		if (n == 0)
			return -1;              /* peer closed */
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		buf += n;
		len -= (size_t)n;
	}
	return 0;
}

static int send_all(int fd, const uint8_t *buf, size_t len)
{
	while (len) {
		ssize_t n = send(fd, buf, len, 0);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		buf += n;
		len -= (size_t)n;
	}
	return 0;
}

static unsigned long now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (unsigned long)ts.tv_sec * 1000ul + (unsigned long)ts.tv_nsec / 1000000ul;
}

/*-----------------------------------------------------------------
 * Capture core access with address virtualisation
 *-----------------------------------------------------------------*/
static uint32_t buf_end_phys(void)
{
	return cfg.buf_base + cfg.buf_size - 4;
}

/* Stop the core and wait until the DDR writer is idle */
static void core_stop(void)
{
	unsigned long t0 = now_ms();

	be->wr32(be, OLB_REG_CFG, 0);
	while ((be->rd32(be, OLB_REG_STS) & OLB_STS_BUSY) && now_ms() - t0 < 200)
		;
}

static void core_init(void)
{
	core_stop();
	be->wr32(be, OLB_REG_BASE, cfg.buf_base);
	be->wr32(be, OLB_REG_END, buf_end_phys());
	be->wr32(be, OLB_REG_TRIG_ENABLE, 0);
	be->wr32(be, OLB_REG_TRIG_SENSE, 0);
	be->wr32(be, OLB_REG_TRIG_LEVEL, 0);
}

static int reg_ok(uint32_t off)
{
	return (off & 3) == 0 && off <= OLB_REG_LAST;
}

static uint32_t to_offset(uint32_t phys)
{
	/* CURRENT may legitimately be END + 4 (full one-shot buffer) */
	if (phys < cfg.buf_base || phys > buf_end_phys() + 4)
		return 0;
	return phys - cfg.buf_base;
}

static uint32_t virt_read(uint32_t off)
{
	uint32_t v = be->rd32(be, off);

	if (off == OLB_REG_BASE || off == OLB_REG_END || off == OLB_REG_CURRENT)
		v = to_offset(v);
	return v;
}

static uint32_t virt_write(uint32_t off, uint32_t val)
{
	if (off == OLB_REG_BASE || off == OLB_REG_END) {
		if ((val & 3) || val > cfg.buf_size - 4)
			return OLB_ST_BAD_ARG;
		val += cfg.buf_base;
	}
	be->wr32(be, off, val);
	return OLB_ST_OK;
}

/*-----------------------------------------------------------------
 * Client session
 *-----------------------------------------------------------------*/
static void serve_client(int fd)
{
	uint8_t req[12];
	uint8_t rsp[24];

	for (;;) {
		uint32_t cmd, a, b;

		if (recv_all(fd, req, sizeof(req)) < 0)
			break;

		cmd = get_le32(req);
		a   = get_le32(req + 4);
		b   = get_le32(req + 8);

		switch (cmd) {
		case OLB_CMD_HELLO:
			put_le32(rsp,      OLB_ST_OK);
			put_le32(rsp + 4,  OLB_PROTO_MAGIC);
			put_le32(rsp + 8,  OLB_PROTO_VERSION);
			put_le32(rsp + 12, cfg.buf_size);
			put_le32(rsp + 16, cfg.sample_hz);
			put_le32(rsp + 20, 0);
			if (send_all(fd, rsp, 24) < 0)
				goto out;
			break;

		case OLB_CMD_READ32:
			if (!reg_ok(a)) {
				put_le32(rsp, OLB_ST_BAD_ARG);
				put_le32(rsp + 4, 0);
			} else {
				put_le32(rsp, OLB_ST_OK);
				put_le32(rsp + 4, virt_read(a));
			}
			if (send_all(fd, rsp, 8) < 0)
				goto out;
			break;

		case OLB_CMD_WRITE32:
			put_le32(rsp, reg_ok(a) ? virt_write(a, b) : OLB_ST_BAD_ARG);
			if (verbose)
				logmsg("wr 0x%02x = 0x%08x", a, b);
			if (send_all(fd, rsp, 4) < 0)
				goto out;
			break;

		case OLB_CMD_READ_MEM:
			if ((a & 3) || (b & 3) || b > OLB_MAX_READ ||
			    a > cfg.buf_size || b > cfg.buf_size - a) {
				put_le32(xfer_buf, OLB_ST_BAD_ARG);
				put_le32(xfer_buf + 4, 0);
				b = 0;
			} else if (be->mem_read(be, cfg.buf_base + a, xfer_buf + 8, b) < 0) {
				put_le32(xfer_buf, OLB_ST_IO);
				put_le32(xfer_buf + 4, 0);
				b = 0;
			} else {
				put_le32(xfer_buf, OLB_ST_OK);
				put_le32(xfer_buf + 4, b);
			}
			if (send_all(fd, xfer_buf, 8 + (size_t)b) < 0)
				goto out;
			break;

		default:
			put_le32(rsp, OLB_ST_BAD_CMD);
			if (send_all(fd, rsp, 4) < 0)
				goto out;
			break;
		}
	}
out:
	/* Never leave a capture running for a client that is gone */
	core_stop();
}

/*-----------------------------------------------------------------
 * Main
 *-----------------------------------------------------------------*/
static void usage(const char *argv0)
{
	printf("olb-server %s - network access to the open-logic-bit capture core\n\n"
	       "usage: %s [options]\n"
	       "  -l, --listen <ip>       listen address        (default 0.0.0.0)\n"
	       "  -p, --port <n>          TCP port              (default %d)\n"
	       "  -r, --reg-base <addr>   register window       (default 0x%08x)\n"
	       "  -b, --buf-base <addr>   capture buffer        (default 0x%08x)\n"
	       "  -s, --buf-size <bytes>  capture buffer size   (default 0x%08x)\n"
	       "  -f, --sample-hz <hz>    base sample clock     (default %u)\n"
	       "  -P, --no-pl-check       do not check the FPGA manager state before\n"
	       "                          touching the PL (devmem backend)\n"
	       "  -A, --afi32 <n>         set S_AXI_HP<n> to 32 bits at start (for a\n"
	       "                          32-bit port when the boot loader did not)\n"
	       "  -1, --once              exit after the first client\n"
	       "  -v, --verbose           log register writes\n"
#ifdef OLB_WITH_SIM
	       "  -B, --backend <name>    devmem | sim          (default sim)\n"
	       "      --sim-cycles <n>    clock cycles per register read (default %u)\n"
	       "      --sim-pattern <p>   counter | uart        (default counter)\n"
#endif
	       , OLB_SERVER_VERSION, argv0, OLB_DEFAULT_PORT,
	       DEF_REG_BASE, DEF_BUF_BASE, DEF_BUF_SIZE, DEF_SAMPLE_HZ
#ifdef OLB_WITH_SIM
	       , cfg.sim_cycles
#endif
	       );
}

int main(int argc, char **argv)
{
	static const struct option opts[] = {
		{ "listen",      required_argument, NULL, 'l' },
		{ "port",        required_argument, NULL, 'p' },
		{ "reg-base",    required_argument, NULL, 'r' },
		{ "buf-base",    required_argument, NULL, 'b' },
		{ "buf-size",    required_argument, NULL, 's' },
		{ "sample-hz",   required_argument, NULL, 'f' },
		{ "once",        no_argument,       NULL, '1' },
		{ "no-pl-check", no_argument,       NULL, 'P' },
		{ "afi32",       required_argument, NULL, 'A' },
		{ "verbose",     no_argument,       NULL, 'v' },
		{ "backend",     required_argument, NULL, 'B' },
		{ "sim-cycles",  required_argument, NULL, 1000 },
		{ "sim-pattern", required_argument, NULL, 1001 },
		{ "help",        no_argument,       NULL, 'h' },
		{ NULL, 0, NULL, 0 }
	};
	const char *listen_ip = "0.0.0.0";
	const char *backend = NULL;
	int port = OLB_DEFAULT_PORT;
	int once = 0;
	int opt, lfd, one = 1;
	struct sockaddr_in sa;

	while ((opt = getopt_long(argc, argv, "l:p:r:b:s:f:1PA:vB:h", opts, NULL)) != -1) {
		switch (opt) {
		case 'l': listen_ip = optarg; break;
		case 'p': port = atoi(optarg); break;
		case 'r': cfg.reg_base  = (uint32_t)strtoul(optarg, NULL, 0); break;
		case 'b': cfg.buf_base  = (uint32_t)strtoul(optarg, NULL, 0); break;
		case 's': cfg.buf_size  = (uint32_t)strtoul(optarg, NULL, 0); break;
		case 'f': cfg.sample_hz = (uint32_t)strtoul(optarg, NULL, 0); break;
		case '1': once = 1; break;
		case 'P': cfg.pl_check = 0; break;
		case 'A':
			if (optarg[0] < '0' || optarg[0] > '3' || optarg[1]) {
				logmsg("--afi32 takes an HP port number, 0..3");
				return 1;
			}
			cfg.afi32 = optarg[0] - '0';
			break;
		case 'v': verbose = 1; break;
		case 'B': backend = optarg; break;
		case 1000: cfg.sim_cycles = (unsigned)strtoul(optarg, NULL, 0); break;
		case 1001: cfg.sim_pattern = optarg; break;
		case 'h': usage(argv[0]); return 0;
		default:  usage(argv[0]); return 1;
		}
	}

	if ((cfg.buf_base & 31) || (cfg.buf_size & 31) || cfg.buf_size < 64) {
		logmsg("buffer base and size must be multiples of 32 bytes");
		return 1;
	}
	if ((uint64_t)cfg.buf_base + cfg.buf_size > 0x100000000ull) {
		logmsg("buffer exceeds the 32-bit address space");
		return 1;
	}

#ifdef OLB_WITH_SIM
	be = &olb_backend_sim;
#else
	be = &olb_backend_devmem;
#endif
	if (backend) {
		if (!strcmp(backend, "devmem"))
			be = &olb_backend_devmem;
#ifdef OLB_WITH_SIM
		else if (!strcmp(backend, "sim"))
			be = &olb_backend_sim;
#endif
		else {
			logmsg("unknown backend '%s'", backend);
			return 1;
		}
	}

	if (be->open(be, &cfg) < 0)
		return 1;

	core_init();
	{
		uint32_t sts = be->rd32(be, OLB_REG_STS);
		logmsg("backend %s, %u channels, buffer %u KiB at 0x%08x, STS 0x%08x",
		       be->name, (sts >> OLB_STS_NUM_CH_SHIFT) & OLB_STS_NUM_CH_MASK,
		       cfg.buf_size / 1024, cfg.buf_base, sts);
		if (sts & OLB_STS_BUF_ERR) {
			logmsg("core rejected the buffer window (STS.BUF_ERR)");
			return 1;
		}
	}

	signal(SIGPIPE, SIG_IGN);

	lfd = socket(AF_INET, SOCK_STREAM, 0);
	if (lfd < 0) {
		perror("olb-server: socket");
		return 1;
	}
	setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

	memset(&sa, 0, sizeof(sa));
	sa.sin_family = AF_INET;
	sa.sin_port = htons((uint16_t)port);
	if (inet_pton(AF_INET, listen_ip, &sa.sin_addr) != 1) {
		logmsg("bad listen address '%s'", listen_ip);
		return 1;
	}
	if (bind(lfd, (struct sockaddr *)&sa, sizeof(sa)) < 0 || listen(lfd, 1) < 0) {
		perror("olb-server: bind/listen");
		return 1;
	}
	logmsg("listening on %s:%d", listen_ip, port);

	for (;;) {
		struct sockaddr_in ca;
		socklen_t cl = sizeof(ca);
		char ip[INET_ADDRSTRLEN];
		int cfd = accept(lfd, (struct sockaddr *)&ca, &cl);

		if (cfd < 0) {
			if (errno == EINTR)
				continue;
			perror("olb-server: accept");
			break;
		}
		setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
		inet_ntop(AF_INET, &ca.sin_addr, ip, sizeof(ip));
		logmsg("client %s connected", ip);

		serve_client(cfd);
		close(cfd);
		logmsg("client %s disconnected", ip);

		if (once)
			break;
	}

	close(lfd);
	be->close(be);
	return 0;
}
