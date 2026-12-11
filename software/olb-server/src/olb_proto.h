/*
 * olb-server wire protocol (shared description, see docs/PROTOCOL.md)
 *
 * TCP, one client at a time. All values are 32-bit little endian.
 *
 *   request  : u32 cmd, u32 a, u32 b                  (12 bytes)
 *   response : u32 status, then a command specific payload
 *
 * Address spaces seen by the client:
 *   registers : byte offset 0x00..0x20 of the capture core
 *   buffer    : byte offset 0 .. buf_size-1 of the capture buffer
 *
 * The server owns the physical location of the capture buffer. The
 * BASE, END and CURRENT registers are exchanged as buffer offsets, so
 * for the client the buffer always starts at 0, and no physical
 * address ever crosses the network.
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef OLB_PROTO_H
#define OLB_PROTO_H

#define OLB_PROTO_MAGIC         0x5a424c4fu     /* "OLBZ" */
#define OLB_PROTO_VERSION       1u
#define OLB_DEFAULT_PORT        7300

/* Commands */
#define OLB_CMD_HELLO           1u  /* -> magic, version, buf_size, sample_hz, flags */
#define OLB_CMD_READ32          2u  /* a = register offset            -> value       */
#define OLB_CMD_WRITE32         3u  /* a = register offset, b = value -> (nothing)   */
#define OLB_CMD_READ_MEM        4u  /* a = buffer offset, b = length  -> len, data   */

/* Status codes */
#define OLB_ST_OK               0u
#define OLB_ST_BAD_CMD          1u
#define OLB_ST_BAD_ARG          2u
#define OLB_ST_IO               3u

/* Largest READ_MEM transfer accepted in one request */
#define OLB_MAX_READ            (1u << 20)

/* Register map of the capture core (gateware/rtl/core/logic_capture_defs.v) */
#define OLB_REG_CFG             0x00u
#define   OLB_CFG_ENABLED       (1u << 0)
#define   OLB_CFG_CLK_SRC       (1u << 1)
#define   OLB_CFG_CLK_DIV_SHIFT 2
#define   OLB_CFG_CLK_DIV_MASK  0xfu
#define   OLB_CFG_WIDTH_SHIFT   6
#define   OLB_CFG_TEST_MODE     (1u << 8)
#define   OLB_CFG_CONT          (1u << 31)
#define OLB_REG_STS             0x04u
#define   OLB_STS_TRIG          (1u << 0)
#define   OLB_STS_WRAPPED       (1u << 1)
#define   OLB_STS_DATA_LOSS     (1u << 2)
#define   OLB_STS_BUF_ERR       (1u << 3)
#define   OLB_STS_BUSY          (1u << 4)
#define   OLB_STS_NUM_CH_SHIFT  24
#define   OLB_STS_NUM_CH_MASK   0x3fu
#define OLB_REG_BASE            0x08u
#define OLB_REG_END             0x0cu
#define OLB_REG_CURRENT         0x10u
#define OLB_REG_SAMPLES         0x14u
#define OLB_REG_TRIG_ENABLE     0x18u
#define OLB_REG_TRIG_SENSE      0x1cu
#define OLB_REG_TRIG_LEVEL      0x20u
#define OLB_REG_LAST            OLB_REG_TRIG_LEVEL

#endif
