/*
 * la_test - open-logic-bit on Zynq: bring-up and capture utility
 *
 * Configures the capture core over its AXI4-Lite register window,
 * runs a one-shot capture into a reserved DDR region and dumps the
 * raw RLE words (or decoded samples) to a file.
 *
 * Build (OpenWrt / any arm-linux-gnueabihf toolchain):
 *   $CC -O2 -Wall -o la_test la_test.c
 *
 * The DDR capture buffer must NOT be managed by the kernel: the PL
 * writes to it through S_AXI_HP0, which is not cache coherent. Keep
 * it out of the kernel's memory map, e.g.
 *
 *   reserved-memory {
 *       #address-cells = <1>;
 *       #size-cells = <1>;
 *       ranges;
 *       la_buffer: la_buffer@1f000000 {
 *           reg = <0x1f000000 0x01000000>;   // 16 MB
 *           no-map;
 *       };
 *   };
 *
 * /dev/mem with O_SYNC gives an uncached mapping, so the CPU sees
 * what the PL wrote without any cache maintenance.
 *
 * Capture sequence (see docs/PORTS.md, "Register map"):
 *   1. CFG = 0, program BASE / END (the core refuses to write to DDR
 *      until both have been written: STS.BUF_ERR)
 *   2. CFG without ENABLED (lets the sample domain resynchronise),
 *      triggers, then CFG | ENABLED
 *   3. wait for enough samples, a full buffer, or a timeout
 *   4. CFG = 0, then wait for STS.BUSY = 0: samples already captured
 *      are still being written out; after BUSY = 0 nothing more is
 *      written and CURRENT is final
 *   5. read (CURRENT - BASE) / 4 words starting at BASE
 *
 * License: Apache 2.0
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <sys/mman.h>
#include <getopt.h>

/* Register file */
#define LA_BUFFER_CFG           0x00
#define   LA_CFG_ENABLED        (1u << 0)
#define   LA_CFG_CLK_SRC        (1u << 1)
#define   LA_CFG_CLK_DIV_SHIFT  2
#define   LA_CFG_WIDTH_SHIFT    6
#define   LA_CFG_TEST_MODE      (1u << 8)
#define   LA_CFG_CONT           (1u << 31)

#define LA_BUFFER_STS           0x04
#define   LA_STS_TRIG           (1u << 0)
#define   LA_STS_WRAPPED        (1u << 1)
#define   LA_STS_DATA_LOSS      (1u << 2)
#define   LA_STS_BUF_ERR        (1u << 3)
#define   LA_STS_BUSY           (1u << 4)
#define   LA_STS_NUM_CH_SHIFT   24
#define   LA_STS_NUM_CH_MASK    0x3f

#define LA_BUFFER_BASE          0x08
#define LA_BUFFER_END           0x0c
#define LA_BUFFER_CURRENT       0x10
#define LA_BUFFER_SAMPLES       0x14
#define LA_BUFFER_TRIG_ENABLE   0x18
#define LA_BUFFER_TRIG_SENSE    0x1c
#define LA_BUFFER_TRIG_LEVEL    0x20

/* Defaults - override on the command line */
#define DEF_REG_BASE            0x43c00000ul
#define DEF_BUF_BASE            0x1f000000ul
#define DEF_BUF_SIZE            (16ul * 1024 * 1024)
#define DEF_TIMEOUT_MS          5000ul
#define SAMPLE_CLOCK_HZ         100000000ul

/* Draining at most 2 K buffered words takes microseconds; this is a
 * safety net only (e.g. HP port not enabled in the PS configuration). */
#define BUSY_TIMEOUT_MS         100ul

static volatile uint32_t *regs;

static inline void wr(uint32_t off, uint32_t val)
{
	regs[off / 4] = val;
}

static inline uint32_t rd(uint32_t off)
{
	return regs[off / 4];
}

static unsigned long now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (unsigned long)ts.tv_sec * 1000ul +
	       (unsigned long)ts.tv_nsec / 1000000ul;
}

static void *map_phys(int fd, unsigned long base, size_t len)
{
	void *p = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		       (off_t)base);
	if (p == MAP_FAILED) {
		fprintf(stderr, "mmap(0x%lx, %zu): %s\n", base, len,
			strerror(errno));
		return NULL;
	}
	return p;
}

static void usage(const char *argv0)
{
	printf("usage: %s [options]\n"
	       "  -r <addr>   register base           (default 0x%lx)\n"
	       "  -b <addr>   capture buffer physical (default 0x%lx)\n"
	       "  -s <bytes>  capture buffer size     (default 0x%lx)\n"
	       "  -c <n>      channel width 16/24/32  (default 16)\n"
	       "  -f <hz>     sample rate, 100 MHz / 1..16 (default 100000000)\n"
	       "  -n <n>      stop after n samples    (default 100000)\n"
	       "  -T <ms>     give up after ms        (default %lu)\n"
	       "  -t          enable internal test pattern generator\n"
	       "  -o <file>   write decoded samples to file (raw uint32)\n"
	       "  -R <file>   write the raw RLE words to file\n",
	       argv0, DEF_REG_BASE, DEF_BUF_BASE, DEF_BUF_SIZE, DEF_TIMEOUT_MS);
}

int main(int argc, char **argv)
{
	unsigned long reg_base = DEF_REG_BASE;
	unsigned long buf_base = DEF_BUF_BASE;
	unsigned long buf_size = DEF_BUF_SIZE;
	unsigned long rate     = SAMPLE_CLOCK_HZ;
	unsigned long limit    = 100000;
	unsigned long timeout  = DEF_TIMEOUT_MS;
	int channels = 16, test_mode = 0, opt;
	const char *out_file = NULL, *raw_file = NULL;

	while ((opt = getopt(argc, argv, "r:b:s:c:f:n:T:to:R:h")) != -1) {
		switch (opt) {
		case 'r': reg_base  = strtoul(optarg, NULL, 0); break;
		case 'b': buf_base  = strtoul(optarg, NULL, 0); break;
		case 's': buf_size  = strtoul(optarg, NULL, 0); break;
		case 'c': channels  = atoi(optarg); break;
		case 'f': rate      = strtoul(optarg, NULL, 0); break;
		case 'n': limit     = strtoul(optarg, NULL, 0); break;
		case 'T': timeout   = strtoul(optarg, NULL, 0); break;
		case 't': test_mode = 1; break;
		case 'o': out_file  = optarg; break;
		case 'R': raw_file  = optarg; break;
		default:  usage(argv[0]); return 1;
		}
	}

	unsigned width_sel;
	switch (channels) {
	case 16: width_sel = 0; break;
	case 24: width_sel = 1; break;
	case 32: width_sel = 2; break;
	default:
		fprintf(stderr, "channels must be 16, 24 or 32\n");
		return 1;
	}

	if (rate == 0 || rate > SAMPLE_CLOCK_HZ ||
	    SAMPLE_CLOCK_HZ % rate != 0 || SAMPLE_CLOCK_HZ / rate > 16) {
		fprintf(stderr, "sample rate %lu Hz not reachable: must be "
			"100 MHz divided by 1..16\n", rate);
		return 1;
	}
	unsigned long clk_div = SAMPLE_CLOCK_HZ / rate - 1;

	if ((buf_base & 3) || (buf_size & 3) || buf_size < 64) {
		fprintf(stderr, "buffer base and size must be word aligned, "
			"size >= 64 bytes\n");
		return 1;
	}

	int fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) {
		perror("open /dev/mem");
		return 1;
	}

	regs = map_phys(fd, reg_base, 0x1000);
	if (!regs)
		return 1;

	volatile uint32_t *buf = map_phys(fd, buf_base, buf_size);
	if (!buf)
		return 1;

	uint32_t sts = rd(LA_BUFFER_STS);
	printf("core reports %u channels\n",
	       (sts >> LA_STS_NUM_CH_SHIFT) & LA_STS_NUM_CH_MASK);

	/* Stop anything in flight and let it drain */
	wr(LA_BUFFER_CFG, 0);
	unsigned long t0 = now_ms();
	while ((rd(LA_BUFFER_STS) & LA_STS_BUSY) &&
	       now_ms() - t0 < BUSY_TIMEOUT_MS)
		;

	/* Buffer window - END is the address of the LAST word */
	uint32_t end_addr = (uint32_t)(buf_base + buf_size - 4);
	wr(LA_BUFFER_BASE, (uint32_t)buf_base);
	wr(LA_BUFFER_END,  end_addr);

	sts = rd(LA_BUFFER_STS);
	if (sts & LA_STS_BUF_ERR) {
		fprintf(stderr, "STS.BUF_ERR: buffer window rejected\n");
		return 1;
	}

	/* Clock / width first, so the sample domain resynchronises */
	uint32_t cfg = ((uint32_t)clk_div << LA_CFG_CLK_DIV_SHIFT) |
		       ((uint32_t)width_sel << LA_CFG_WIDTH_SHIFT) |
		       (test_mode ? LA_CFG_TEST_MODE : 0);
	wr(LA_BUFFER_CFG, cfg);

	/* No triggers: start capturing immediately */
	wr(LA_BUFFER_TRIG_ENABLE, 0);
	wr(LA_BUFFER_TRIG_SENSE,  0);
	wr(LA_BUFFER_TRIG_LEVEL,  0);

	/* Go */
	wr(LA_BUFFER_CFG, cfg | LA_CFG_ENABLED);
	printf("capturing (rate %lu Hz, %d channels)...\n", rate, channels);

	uint32_t samples = 0;
	t0 = now_ms();
	for (;;) {
		samples = rd(LA_BUFFER_SAMPLES);
		if (samples >= limit)
			break;
		sts = rd(LA_BUFFER_STS);
		if (sts & LA_STS_DATA_LOSS) {
			fprintf(stderr, "data loss - capture FIFO overflowed\n");
			break;
		}
		/* One-shot buffer full: CURRENT = END + 4 */
		if (rd(LA_BUFFER_CURRENT) == end_addr + 4) {
			printf("buffer full\n");
			break;
		}
		if (now_ms() - t0 >= timeout) {
			printf("timeout\n");
			break;
		}
		usleep(1000);
	}

	/* Stop, then wait until everything captured so far is in DDR */
	wr(LA_BUFFER_CFG, 0);
	t0 = now_ms();
	while ((sts = rd(LA_BUFFER_STS)) & LA_STS_BUSY) {
		if (now_ms() - t0 >= BUSY_TIMEOUT_MS) {
			fprintf(stderr, "STS.BUSY stuck - DDR writes not "
				"completing (S_AXI_HP0 enabled and clocked?)\n");
			return 1;
		}
	}

	uint32_t current = rd(LA_BUFFER_CURRENT);
	samples = rd(LA_BUFFER_SAMPLES);

	if (current < buf_base || current > end_addr + 4) {
		fprintf(stderr, "CURRENT 0x%08x outside the buffer\n", current);
		return 1;
	}

	unsigned long words = (current - buf_base) / 4;
	printf("captured %u samples in %lu RLE words (%.2f x compression)\n",
	       samples, words, words ? (double)samples / (double)words : 0.0);

	if (sts & LA_STS_DATA_LOSS)
		fprintf(stderr, "warning: STS.DATA_LOSS set\n");

	if (raw_file) {
		FILE *f = fopen(raw_file, "wb");
		if (!f) { perror(raw_file); return 1; }
		for (unsigned long i = 0; i < words; i++) {
			uint32_t w = buf[i];
			fwrite(&w, 4, 1, f);
		}
		fclose(f);
		printf("raw RLE words -> %s\n", raw_file);
	}

	if (out_file) {
		FILE *f = fopen(out_file, "wb");
		if (!f) { perror(out_file); return 1; }
		unsigned long total = 0;
		for (unsigned long i = 0; i < words; i++) {
			uint32_t w      = buf[i];
			uint32_t value  = w & ((channels == 32) ? 0xffffffffu
					       : ((1u << channels) - 1));
			uint32_t repeat = (channels == 32) ? 1
					  : (w >> channels);
			for (uint32_t j = 0; j < repeat; j++)
				fwrite(&value, 4, 1, f);
			total += repeat;
		}
		fclose(f);
		printf("%lu decoded samples -> %s\n", total, out_file);
	}

	return 0;
}
