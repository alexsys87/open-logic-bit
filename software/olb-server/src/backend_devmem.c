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
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "olb_backend.h"

struct devmem_priv {
	int fd;
	volatile uint32_t *regs;
	volatile uint32_t *buf;
	uint32_t buf_base;
	uint32_t buf_size;
};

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

	p->fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (p->fd < 0) {
		perror("olb-server: open /dev/mem");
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
