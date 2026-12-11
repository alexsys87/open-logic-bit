/*
 * This file is part of the libsigrok project.
 *
 * Copyright (C) 2021 Ultra-Embedded <admin@ultra-embedded.com>
 * Copyright (C) 2026 open-logic-bit Zynq port contributors
 *
 * Driver for the open-logic-bit capture core on Zynq-7000, reached
 * through olb-server over TCP. Register handling and trigger mapping
 * are based on the "open-logic-bit" driver by Ultra-Embedded.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

#ifndef LIBSIGROK_HARDWARE_OLB_ZYNQ_PROTOCOL_H
#define LIBSIGROK_HARDWARE_OLB_ZYNQ_PROTOCOL_H

#include <stdint.h>
#include <glib.h>
#include <libsigrok/libsigrok.h>
#include "libsigrok-internal.h"

#define LOG_PREFIX "olb-zynq"

/* olb-server wire protocol (software/olb-server/src/olb_proto.h) */
#define OLBZ_MAGIC              0x5a424c4fu
#define OLBZ_PROTO_VERSION      1u
#define OLBZ_DEFAULT_PORT       "7300"

#define OLBZ_CMD_HELLO          1u
#define OLBZ_CMD_READ32         2u
#define OLBZ_CMD_WRITE32        3u
#define OLBZ_CMD_READ_MEM       4u

#define OLBZ_ST_OK              0u
#define OLBZ_MAX_READ           (1u << 20)

/* Capture core registers */
#define OLBZ_REG_CFG            0x00u
#define   OLBZ_CFG_ENABLED      (1u << 0)
#define   OLBZ_CFG_CLK_DIV_SHIFT 2
#define   OLBZ_CFG_WIDTH_SHIFT  6
#define   OLBZ_CFG_TEST_MODE    (1u << 8)
#define OLBZ_REG_STS            0x04u
#define   OLBZ_STS_TRIG         (1u << 0)
#define   OLBZ_STS_DATA_LOSS    (1u << 2)
#define   OLBZ_STS_BUF_ERR      (1u << 3)
#define   OLBZ_STS_BUSY         (1u << 4)
#define   OLBZ_STS_NUM_CH_SHIFT 24
#define   OLBZ_STS_NUM_CH_MASK  0x3fu
#define OLBZ_REG_BASE           0x08u
#define OLBZ_REG_END            0x0cu
#define OLBZ_REG_CURRENT        0x10u
#define OLBZ_REG_SAMPLES        0x14u
#define OLBZ_REG_TRIG_ENABLE    0x18u
#define OLBZ_REG_TRIG_SENSE     0x1cu
#define OLBZ_REG_TRIG_LEVEL     0x20u

/* CLK_DIV is 4 bits: base clock / 1 .. 16 */
#define OLBZ_NUM_RATES          16

#define OLBZ_POLL_MS            20
#define OLBZ_IO_TIMEOUT_MS      10000

struct dev_context {
	/* Connection (own socket code: works with libsigrok 0.5.x too) */
	char *host;
	char *port;
	int fd;                         /* -1 when closed */

	/* From the server / core */
	uint32_t buf_size;
	uint32_t base_hz;
	uint32_t num_channels;          /* 16, 24 or 32 */
	uint64_t samplerates[OLBZ_NUM_RATES];

	/* Settings */
	uint64_t samplerate;
	uint64_t limit_samples;
	gboolean test_mode;

	/* Per acquisition */
	uint32_t trig_enable;
	uint32_t trig_sense;
	uint32_t trig_level;
	uint32_t width;                 /* capture width in bits: 16, 24, 32 */
	uint32_t end_off;               /* END register value (buffer offset) */
	gboolean running;
};

SR_PRIV int olbz_connect(struct dev_context *devc);
SR_PRIV void olbz_disconnect(struct dev_context *devc);
SR_PRIV int olbz_hello(struct dev_context *devc);
SR_PRIV int olbz_read32(struct dev_context *devc, uint32_t off, uint32_t *val);
SR_PRIV int olbz_write32(struct dev_context *devc, uint32_t off, uint32_t val);
SR_PRIV int olbz_read_mem(struct dev_context *devc, uint32_t off,
	uint8_t *buf, uint32_t len);

SR_PRIV void olbz_init_samplerates(struct dev_context *devc);
SR_PRIV int olbz_convert_triggers(const struct sr_dev_inst *sdi);
SR_PRIV int olbz_start(const struct sr_dev_inst *sdi);
SR_PRIV int olbz_finish(const struct sr_dev_inst *sdi);
SR_PRIV int olbz_receive_data(int fd, int revents, void *cb_data);

#endif
