/*
 * olb-server - hardware access backends
 *
 *   devmem : real hardware, registers and buffer mapped from /dev/mem
 *   sim    : Verilator model of logic_analyzer_axi (test builds only)
 *
 * All addresses passed to a backend are physical: the server core does
 * the translation between client buffer offsets and physical addresses.
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef OLB_BACKEND_H
#define OLB_BACKEND_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

struct olb_config {
	uint32_t reg_base;      /* physical address of the register window */
	uint32_t buf_base;      /* physical address of the capture buffer  */
	uint32_t buf_size;      /* bytes, multiple of 32                    */
	uint32_t sample_hz;     /* sample clock reported to clients         */
	int pl_check;           /* devmem: refuse to start on an empty PL   */
	int afi32;              /* devmem: HP port to set to 32 bits, or -1 */
	unsigned sim_cycles;    /* sim backend: clock cycles per register read */
	const char *sim_pattern;/* sim backend: probe stimulus name          */
};

struct olb_backend {
	const char *name;
	int      (*open)(struct olb_backend *b, const struct olb_config *cfg);
	void     (*close)(struct olb_backend *b);
	uint32_t (*rd32)(struct olb_backend *b, uint32_t reg_off);
	void     (*wr32)(struct olb_backend *b, uint32_t reg_off, uint32_t val);
	/* Copy len bytes from physical address phys (word aligned) */
	int      (*mem_read)(struct olb_backend *b, uint32_t phys, void *dst,
			     uint32_t len);
	void *priv;
};

extern struct olb_backend olb_backend_devmem;
#ifdef OLB_WITH_SIM
extern struct olb_backend olb_backend_sim;
#endif

#ifdef __cplusplus
}
#endif

#endif
