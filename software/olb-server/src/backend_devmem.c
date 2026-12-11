/*
 * olb-server - /dev/mem backend (real hardware)
 *
 * The register window and the capture buffer are mapped with O_SYNC,
 * i.e. uncached. The buffer is written by the PL through S_AXI_HP0,
 * which is not cache coherent, so an uncached mapping is the only way
 * to see the data without cache maintenance (not available from user
 * space on ARMv7). The buffer must be excluded from the kernel with a
 * reserved-memory node (no-map).
 *
 * Uncached mappings on ARM are device/strongly-ordered memory: no
 * unaligned access, no multi-word NEON loads. Everything is copied
 * word by word through volatile pointers.
 *
 * SPDX-License-Identifier: Apache-2.0
 */
/* 64-bit off_t: the PS registers (0xf8000000) are above 2 GiB. Current
 * glibc and musl handle that anyway; older C libraries sign-extend a
 * 32-bit off_t in mmap() */
#define _FILE_OFFSET_BITS 64

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "olb_backend.h"

/* Test builds point this at a plain file standing in for physical memory */
#ifndef OLB_DEVMEM
#define OLB_DEVMEM "/dev/mem"
#endif

struct devmem_priv {
	int fd;
	volatile uint32_t *regs;
	volatile uint32_t *buf;
	uint32_t buf_base;
	uint32_t buf_size;
};

/*
 * PL state check. An AXI access to the PL before a bitstream is loaded
 * never completes on Zynq-7000: the CPU hangs. The kernel's Zynq FPGA
 * manager reports "operating" once PCFG_DONE is set (also when U-Boot
 * loaded the bitstream). Returns 0 when the PL is configured or the state
 * cannot be known (no FPGA manager in the kernel: warning only), -1 when
 * every FPGA manager reports another state.
 * OLB_FPGA_MGR_DIR overrides /sys/class/fpga_manager (tests).
 */
static int pl_configured(void)
{
	const char *dir = getenv("OLB_FPGA_MGR_DIR");
	char path[512], state[64], seen[128] = "";
	struct dirent *de;
	DIR *d;
	int found = 0;

	if (!dir || !*dir)
		dir = "/sys/class/fpga_manager";
	d = opendir(dir);
	if (!d) {
		fprintf(stderr, "olb-server: warning: %s: %s; cannot check that the "
			"bitstream is loaded\n", dir, strerror(errno));
		return 0;
	}
	while ((de = readdir(d)) != NULL) {
		FILE *f;
		size_t n;

		if (de->d_name[0] == '.')
			continue;
		snprintf(path, sizeof(path), "%s/%s/state", dir, de->d_name);
		f = fopen(path, "r");
		if (!f)
			continue;
		n = fread(state, 1, sizeof(state) - 1, f);
		fclose(f);
		state[n] = 0;
		state[strcspn(state, "\r\n")] = 0;
		found++;
		if (!strcmp(state, "operating")) {
			closedir(d);
			return 0;
		}
		snprintf(seen + strlen(seen), sizeof(seen) - strlen(seen),
			 "%s%.40s: %.40s", seen[0] ? ", " : "", de->d_name, state);
	}
	closedir(d);
	if (!found) {
		fprintf(stderr, "olb-server: warning: no FPGA manager in %s; cannot "
			"check that the bitstream is loaded\n", dir);
		return 0;
	}
	fprintf(stderr, "olb-server: the PL is not configured (%s): load the "
		"bitstream first; an access to an empty PL hangs the CPU "
		"(--no-pl-check / -P skips this check)\n", seen);
	return -1;
}

/*
 * Put S_AXI_HP<n> (AFI<n>) into 32-bit mode: 32BitEn, bit 0 of
 * AFI_RDCHAN_CTRL (+0x00) and AFI_WRCHAN_CTRL (+0x14). The design's own
 * ps7_init does this when the port is 32 bits wide in Vivado; a boot
 * loader with a fixed PS configuration (the Alpine S9 SPL) leaves every
 * HP port in its 64-bit reset state, and a 32-bit master then gets every
 * other word wrong. Only for a port that nothing else uses at that moment.
 */
static int afi_set_32bit(int fd, int port)
{
	const uint32_t base = 0xf8008000u + 0x1000u * (uint32_t)port;
	volatile uint32_t *afi;
	uint32_t rd0, wr0;

	afi = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		   (off_t)base);
	if (afi == MAP_FAILED) {
		fprintf(stderr, "olb-server: mmap AFI%d (0x%08x): %s\n", port, base,
			strerror(errno));
		return -1;
	}
	rd0 = afi[0x00 / 4];
	wr0 = afi[0x14 / 4];
	afi[0x00 / 4] = rd0 | 1u;
	afi[0x14 / 4] = wr0 | 1u;
	fprintf(stderr, "olb-server: S_AXI_HP%d set to 32 bits (AFI%d RDCHAN_CTRL "
		"0x%08x -> 0x%08x, WRCHAN_CTRL 0x%08x -> 0x%08x)\n", port, port,
		rd0, afi[0x00 / 4], wr0, afi[0x14 / 4]);
	munmap((void *)afi, 0x1000);
	return 0;
}

/*
 * The capture buffer must not be RAM the kernel uses: the PL would write
 * over it. A reserved-memory node with no-map takes the range out of
 * "System RAM" in /proc/iomem (ARM lists no-map ranges nowhere).
 * Returns -1 on overlap, 0 otherwise (also when /proc/iomem cannot be
 * read or shows no addresses: warning only).
 * OLB_IOMEM overrides /proc/iomem (tests).
 */
static int buffer_outside_ram(uint32_t base, uint32_t size)
{
	const char *path = getenv("OLB_IOMEM");
	unsigned long long s, e, last = (unsigned long long)base + size - 1;
	char line[256];
	int seen = 0, bad = 0;
	FILE *f;

	if (!path || !*path)
		path = "/proc/iomem";
	f = fopen(path, "r");
	if (!f) {
		fprintf(stderr, "olb-server: warning: %s: %s; cannot check that the "
			"buffer is outside kernel RAM\n", path, strerror(errno));
		return 0;
	}
	while (fgets(line, sizeof(line), f)) {
		if (line[0] == ' ' || !strstr(line, ": System RAM"))
			continue;
		if (sscanf(line, "%llx-%llx", &s, &e) != 2)
			continue;
		if (e)
			seen = 1;
		if (s <= last && e >= base) {
			fprintf(stderr, "olb-server: buffer 0x%08x-0x%08llx overlaps kernel "
				"RAM (System RAM %08llx-%08llx): reserve it with a "
				"reserved-memory node with no-map\n", base, last, s, e);
			bad = 1;
		}
	}
	fclose(f);
	if (!seen && !bad)
		fprintf(stderr, "olb-server: warning: no System RAM addresses in %s "
			"(not root?); cannot check the buffer\n", path);
	return bad ? -1 : 0;
}

static void *map_phys(int fd, uint32_t base, size_t len)
{
	void *p = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		       (off_t)base);
	if (p == MAP_FAILED) {
		fprintf(stderr, "olb-server: mmap(0x%08x, %zu): %s\n", base, len,
			strerror(errno));
		return NULL;
	}
	return p;
}

static int devmem_open(struct olb_backend *b, const struct olb_config *cfg)
{
	struct devmem_priv *p = calloc(1, sizeof(*p));

	if (!p)
		return -1;

	if (cfg->pl_check && pl_configured() < 0) {
		free(p);
		return -1;
	}

	if (buffer_outside_ram(cfg->buf_base, cfg->buf_size) < 0) {
		free(p);
		return -1;
	}

	p->fd = open(OLB_DEVMEM, O_RDWR | O_SYNC);
	if (p->fd < 0) {
		perror("olb-server: open /dev/mem");
		free(p);
		return -1;
	}

	if (cfg->afi32 >= 0 && afi_set_32bit(p->fd, cfg->afi32) < 0) {
		close(p->fd);
		free(p);
		return -1;
	}

	p->regs = (volatile uint32_t *)map_phys(p->fd, cfg->reg_base, 0x1000);
	p->buf  = (volatile uint32_t *)map_phys(p->fd, cfg->buf_base, cfg->buf_size);
	if (!p->regs || !p->buf) {
		close(p->fd);
		free(p);
		return -1;
	}

	p->buf_base = cfg->buf_base;
	p->buf_size = cfg->buf_size;
	b->priv = p;
	return 0;
}

static void devmem_close(struct olb_backend *b)
{
	struct devmem_priv *p = (struct devmem_priv *)b->priv;

	if (!p)
		return;
	munmap((void *)p->regs, 0x1000);
	munmap((void *)p->buf, p->buf_size);
	close(p->fd);
	free(p);
	b->priv = NULL;
}

static uint32_t devmem_rd32(struct olb_backend *b, uint32_t off)
{
	struct devmem_priv *p = (struct devmem_priv *)b->priv;

	return p->regs[off / 4];
}

static void devmem_wr32(struct olb_backend *b, uint32_t off, uint32_t val)
{
	struct devmem_priv *p = (struct devmem_priv *)b->priv;

	p->regs[off / 4] = val;
}

static int devmem_mem_read(struct olb_backend *b, uint32_t phys, void *dst,
			   uint32_t len)
{
	struct devmem_priv *p = (struct devmem_priv *)b->priv;
	uint32_t *out = (uint32_t *)dst;
	uint32_t first = (phys - p->buf_base) / 4;
	uint32_t i;

	for (i = 0; i < len / 4; i++)
		out[i] = p->buf[first + i];
	return 0;
}

struct olb_backend olb_backend_devmem = {
	.name     = "devmem",
	.open     = devmem_open,
	.close    = devmem_close,
	.rd32     = devmem_rd32,
	.wr32     = devmem_wr32,
	.mem_read = devmem_mem_read,
	.priv     = NULL,
};
