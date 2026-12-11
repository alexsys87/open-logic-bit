/*
 * This file is part of the libsigrok project.
 *
 * Copyright (C) 2021 Ultra-Embedded <admin@ultra-embedded.com>
 * Copyright (C) 2026 open-logic-bit Zynq port contributors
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

#include <config.h>
#include <string.h>
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#define CLOSESOCKET closesocket
#else
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#define CLOSESOCKET close
#endif
#include "protocol.h"

#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0          /* Windows / macOS: no SIGPIPE on send() */
#endif

/*-----------------------------------------------------------------
 * Transport
 *
 * Plain blocking sockets with send/receive timeouts. libsigrok 0.6
 * has TCP helpers of its own, but 0.5.x (Debian/Ubuntu, OpenWrt feed)
 * does not, and supporting both lets the driver drop into the
 * libsigrok that a distribution's PulseView is linked against.
 *-----------------------------------------------------------------*/
static int send_all(struct dev_context *devc, const uint8_t *buf, size_t len)
{
	while (len) {
		int n = send(devc->fd, (const char *)buf, (int)len, MSG_NOSIGNAL);
		if (n <= 0) {
			sr_err("Sending to olb-server failed.");
			return SR_ERR_IO;
		}
		buf += n;
		len -= (size_t)n;
	}
	return SR_OK;
}

static int recv_all(struct dev_context *devc, uint8_t *buf, size_t len)
{
	while (len) {
		int n = recv(devc->fd, (char *)buf, (int)len, 0);
		if (n <= 0) {
			sr_err("Connection to olb-server lost or timed out.");
			return SR_ERR_IO;
		}
		buf += n;
		len -= (size_t)n;
	}
	return SR_OK;
}

static int request(struct dev_context *devc, uint32_t cmd, uint32_t a,
	uint32_t b, uint32_t *status)
{
	uint8_t req[12], st[4];

	if (devc->fd < 0)
		return SR_ERR_IO;
	WL32(req, cmd);
	WL32(req + 4, a);
	WL32(req + 8, b);
	if (send_all(devc, req, sizeof(req)) != SR_OK)
		return SR_ERR_IO;
	if (recv_all(devc, st, sizeof(st)) != SR_OK)
		return SR_ERR_IO;
	*status = RL32(st);
	return SR_OK;
}

static void set_socket_options(int fd)
{
	int one = 1;
#ifdef _WIN32
	DWORD ms = OLBZ_IO_TIMEOUT_MS;

	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&ms, sizeof(ms));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, (const char *)&ms, sizeof(ms));
#else
	struct timeval tv;

	tv.tv_sec = OLBZ_IO_TIMEOUT_MS / 1000;
	tv.tv_usec = (OLBZ_IO_TIMEOUT_MS % 1000) * 1000;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
#endif
	/* Request / response protocol: no Nagle delay */
	setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (const char *)&one, sizeof(one));
}

SR_PRIV int olbz_connect(struct dev_context *devc)
{
	struct addrinfo hints, *res, *ai;
	int fd = -1;

	if (devc->fd >= 0)
		return SR_OK;

	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	hints.ai_protocol = IPPROTO_TCP;

	if (getaddrinfo(devc->host, devc->port, &hints, &res) != 0) {
		sr_err("Cannot resolve %s.", devc->host);
		return SR_ERR_IO;
	}
	for (ai = res; ai; ai = ai->ai_next) {
		fd = (int)socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
		if (fd < 0)
			continue;
		if (connect(fd, ai->ai_addr, (int)ai->ai_addrlen) == 0)
			break;
		CLOSESOCKET(fd);
		fd = -1;
	}
	freeaddrinfo(res);

	if (fd < 0) {
		sr_err("Cannot connect to olb-server at %s port %s.",
			devc->host, devc->port);
		return SR_ERR_IO;
	}
	set_socket_options(fd);
	devc->fd = fd;
	return SR_OK;
}

SR_PRIV void olbz_disconnect(struct dev_context *devc)
{
	if (devc->fd >= 0) {
		CLOSESOCKET(devc->fd);
		devc->fd = -1;
	}
}

SR_PRIV int olbz_hello(struct dev_context *devc)
{
	uint8_t rsp[20];
	uint32_t st;

	if (request(devc, OLBZ_CMD_HELLO, 0, 0, &st) != SR_OK)
		return SR_ERR_IO;
	if (recv_all(devc, rsp, sizeof(rsp)) != SR_OK)
		return SR_ERR_IO;
	if (st != OLBZ_ST_OK || RL32(rsp) != OLBZ_MAGIC) {
		sr_err("Peer is not an olb-server.");
		return SR_ERR;
	}
	if (RL32(rsp + 4) != OLBZ_PROTO_VERSION) {
		sr_err("Unsupported olb-server protocol version %u.", RL32(rsp + 4));
		return SR_ERR;
	}
	devc->buf_size = RL32(rsp + 8);
	devc->base_hz  = RL32(rsp + 12);
	if (devc->buf_size < 64 || !devc->base_hz) {
		sr_err("olb-server reported an unusable configuration.");
		return SR_ERR;
	}
	return SR_OK;
}

SR_PRIV int olbz_read32(struct dev_context *devc, uint32_t off, uint32_t *val)
{
	uint8_t v[4];
	uint32_t st;

	if (request(devc, OLBZ_CMD_READ32, off, 0, &st) != SR_OK)
		return SR_ERR_IO;
	if (recv_all(devc, v, sizeof(v)) != SR_OK)
		return SR_ERR_IO;
	if (st != OLBZ_ST_OK) {
		sr_err("Register read 0x%02x failed (%u).", off, st);
		return SR_ERR;
	}
	*val = RL32(v);
	return SR_OK;
}

SR_PRIV int olbz_write32(struct dev_context *devc, uint32_t off, uint32_t val)
{
	uint32_t st;

	if (request(devc, OLBZ_CMD_WRITE32, off, val, &st) != SR_OK)
		return SR_ERR_IO;
	if (st != OLBZ_ST_OK) {
		sr_err("Register write 0x%02x = 0x%08x rejected (%u).", off, val, st);
		return SR_ERR;
	}
	return SR_OK;
}

SR_PRIV int olbz_read_mem(struct dev_context *devc, uint32_t off,
	uint8_t *buf, uint32_t len)
{
	uint8_t hdr[4];
	uint32_t st, n;

	while (len) {
		n = MIN(len, OLBZ_MAX_READ);
		if (request(devc, OLBZ_CMD_READ_MEM, off, n, &st) != SR_OK)
			return SR_ERR_IO;
		if (recv_all(devc, hdr, sizeof(hdr)) != SR_OK)
			return SR_ERR_IO;
		if (st != OLBZ_ST_OK || RL32(hdr) != n) {
			sr_err("Buffer read at 0x%08x failed (%u).", off, st);
			return SR_ERR;
		}
		if (recv_all(devc, buf, n) != SR_OK)
			return SR_ERR_IO;
		buf += n;
		off += n;
		len -= n;
	}
	return SR_OK;
}

/*-----------------------------------------------------------------
 * Configuration helpers
 *-----------------------------------------------------------------*/
SR_PRIV void olbz_init_samplerates(struct dev_context *devc)
{
	int i;

	/* Ascending: base / 16 ... base / 1 */
	for (i = 0; i < OLBZ_NUM_RATES; i++)
		devc->samplerates[i] = devc->base_hz / (uint64_t)(OLBZ_NUM_RATES - i);
}

/* Capture width from the highest enabled channel (narrower = better RLE) */
static uint32_t pick_width(const struct sr_dev_inst *sdi)
{
	struct dev_context *devc = sdi->priv;
	const GSList *l;
	int top = -1;

	for (l = sdi->channels; l; l = l->next) {
		const struct sr_channel *ch = l->data;
		if (ch->enabled && ch->index > top)
			top = ch->index;
	}
	if (top < 16)
		return MIN(16u, devc->num_channels);
	if (top < 24)
		return MIN(24u, devc->num_channels);
	return 32;
}

SR_PRIV int olbz_convert_triggers(const struct sr_dev_inst *sdi)
{
	struct dev_context *devc = sdi->priv;
	struct sr_trigger *trigger;
	struct sr_trigger_stage *stage;
	struct sr_trigger_match *match;
	const GSList *l, *m;
	uint32_t bit;

	devc->trig_enable = 0;
	devc->trig_sense  = 0;
	devc->trig_level  = 0;

	if (!(trigger = sr_session_trigger_get(sdi->session)))
		return SR_OK;

	if (g_slist_length(trigger->stages) > 1) {
		sr_err("This device only supports 1 trigger stage.");
		return SR_ERR;
	}

	for (l = trigger->stages; l; l = l->next) {
		stage = l->data;
		for (m = stage->matches; m; m = m->next) {
			match = m->data;
			if (!match->channel->enabled)
				continue;
			if ((uint32_t)match->channel->index >= devc->width) {
				sr_err("Trigger on channel %d is outside the "
					"capture width.", match->channel->index);
				return SR_ERR;
			}
			bit = 1u << match->channel->index;

			switch (match->match) {
			case SR_TRIGGER_ONE:
				devc->trig_sense |= bit;
				devc->trig_level |= bit;
				break;
			case SR_TRIGGER_ZERO:
				devc->trig_level |= bit;
				break;
			case SR_TRIGGER_RISING:
				devc->trig_sense |= bit;
				break;
			case SR_TRIGGER_FALLING:
				break;
			default:
				sr_err("Unsupported trigger type on channel %d.",
					match->channel->index);
				return SR_ERR;
			}
			devc->trig_enable |= bit;
		}
	}

	sr_dbg("Trigger enable/sense/level = 0x%08x / 0x%08x / 0x%08x.",
		devc->trig_enable, devc->trig_sense, devc->trig_level);
	return SR_OK;
}

/* Stop the core and wait until everything captured is in DDR */
static int stop_and_drain(struct dev_context *devc)
{
	uint32_t sts;
	gint64 t0;

	if (olbz_write32(devc, OLBZ_REG_CFG, 0) != SR_OK)
		return SR_ERR;

	t0 = g_get_monotonic_time();
	do {
		if (olbz_read32(devc, OLBZ_REG_STS, &sts) != SR_OK)
			return SR_ERR;
		if (!(sts & OLBZ_STS_BUSY))
			return SR_OK;
	} while (g_get_monotonic_time() - t0 < 2 * G_USEC_PER_SEC);

	sr_err("Capture core stays busy: DDR writes are not completing.");
	return SR_ERR;
}

/*-----------------------------------------------------------------
 * Acquisition
 *-----------------------------------------------------------------*/
SR_PRIV int olbz_start(const struct sr_dev_inst *sdi)
{
	struct dev_context *devc = sdi->priv;
	uint32_t cfg, div, wsel, sts;

	devc->width = pick_width(sdi);
	if (olbz_convert_triggers(sdi) != SR_OK)
		return SR_ERR;

	div  = (uint32_t)(devc->base_hz / devc->samplerate) - 1;
	wsel = (devc->width == 16) ? 0 : (devc->width == 24) ? 1 : 2;
	cfg  = (div << OLBZ_CFG_CLK_DIV_SHIFT) | (wsel << OLBZ_CFG_WIDTH_SHIFT);
	if (devc->test_mode)
		cfg |= OLBZ_CFG_TEST_MODE;

	if (stop_and_drain(devc) != SR_OK)
		return SR_ERR;

	/* Whole buffer, one-shot (buffer offsets, the server translates) */
	devc->end_off = devc->buf_size - 4;
	if (olbz_write32(devc, OLBZ_REG_BASE, 0) != SR_OK ||
	    olbz_write32(devc, OLBZ_REG_END, devc->end_off) != SR_OK)
		return SR_ERR;

	if (olbz_read32(devc, OLBZ_REG_STS, &sts) != SR_OK)
		return SR_ERR;
	if (sts & OLBZ_STS_BUF_ERR) {
		sr_err("Capture core rejected the buffer window.");
		return SR_ERR;
	}

	/* Clock and width first: lets the sample domain resynchronise */
	if (olbz_write32(devc, OLBZ_REG_CFG, cfg) != SR_OK ||
	    olbz_write32(devc, OLBZ_REG_TRIG_ENABLE, devc->trig_enable) != SR_OK ||
	    olbz_write32(devc, OLBZ_REG_TRIG_SENSE, devc->trig_sense) != SR_OK ||
	    olbz_write32(devc, OLBZ_REG_TRIG_LEVEL, devc->trig_level) != SR_OK ||
	    olbz_write32(devc, OLBZ_REG_CFG, cfg | OLBZ_CFG_ENABLED) != SR_OK)
		return SR_ERR;

	sr_info("Capture started: %" PRIu64 " Hz, %u-bit, limit %" PRIu64 " samples.",
		devc->samplerate, devc->width, devc->limit_samples);
	devc->running = TRUE;
	return SR_OK;
}

SR_PRIV int olbz_receive_data(int fd, int revents, void *cb_data)
{
	const struct sr_dev_inst *sdi = cb_data;
	struct dev_context *devc;
	uint32_t samples, current, sts;

	(void)fd;
	(void)revents;

	if (!sdi || !(devc = sdi->priv) || !devc->running)
		return TRUE;

	if (olbz_read32(devc, OLBZ_REG_SAMPLES, &samples) != SR_OK ||
	    olbz_read32(devc, OLBZ_REG_CURRENT, &current) != SR_OK ||
	    olbz_read32(devc, OLBZ_REG_STS, &sts) != SR_OK) {
		sr_dev_acquisition_stop((struct sr_dev_inst *)sdi);
		return TRUE;
	}

	if (sts & OLBZ_STS_DATA_LOSS)
		sr_err("Data loss: the capture core could not keep up "
			"(sample rate too high for the DDR path).");

	if ((devc->limit_samples && samples >= devc->limit_samples) ||
	    current == devc->end_off + 4 || (sts & OLBZ_STS_DATA_LOSS))
		sr_dev_acquisition_stop((struct sr_dev_inst *)sdi);

	return TRUE;
}

static void send_trigger(const struct sr_dev_inst *sdi)
{
	struct sr_datafeed_packet packet;

	packet.type = SR_DF_TRIGGER;
	packet.payload = NULL;
	sr_session_send(sdi, &packet);
}

/* Expands RLE words into sigrok logic packets */
struct emitter {
	const struct sr_dev_inst *sdi;
	uint8_t *buf;
	size_t fill;            /* samples in buf */
	size_t cap;             /* buf capacity in samples */
	unsigned unitsize;
	uint64_t sent;
	uint64_t limit;         /* 0 = none */
};

static void emit_flush(struct emitter *e)
{
	struct sr_datafeed_packet packet;
	struct sr_datafeed_logic logic;

	if (!e->fill)
		return;
	logic.length = e->fill * e->unitsize;
	logic.unitsize = e->unitsize;
	logic.data = e->buf;
	packet.type = SR_DF_LOGIC;
	packet.payload = &logic;
	sr_session_send(e->sdi, &packet);
	e->fill = 0;
}

/* Returns FALSE once the sample limit is reached */
static gboolean emit_run(struct emitter *e, uint32_t value, uint32_t count)
{
	while (count) {
		if (e->limit && e->sent >= e->limit)
			return FALSE;
		uint8_t *p = e->buf + e->fill * e->unitsize;
		if (e->unitsize == 2)
			WL16(p, value);
		else
			WL32(p, value);
		e->fill++;
		e->sent++;
		count--;
		if (e->fill == e->cap)
			emit_flush(e);
	}
	return TRUE;
}

SR_PRIV int olbz_finish(const struct sr_dev_inst *sdi)
{
	struct dev_context *devc = sdi->priv;
	struct emitter e;
	uint32_t current, sts, words, chunk, i;
	uint8_t *raw;
	gboolean has_trig, edge_trig, trig_sent = FALSE, more = TRUE;
	gboolean first = TRUE;
	uint32_t off;
	int ret = SR_OK;

	if (!devc->running)
		return SR_OK;
	devc->running = FALSE;

	if (stop_and_drain(devc) != SR_OK ||
	    olbz_read32(devc, OLBZ_REG_CURRENT, &current) != SR_OK ||
	    olbz_read32(devc, OLBZ_REG_STS, &sts) != SR_OK)
		return SR_ERR;

	if (current > devc->end_off + 4)
		current = 0;
	words = current / 4;
	sr_info("Uploading %u words (STS 0x%08x).", words, sts);
	if (!words)
		return SR_OK;

	has_trig  = devc->trig_enable != 0;
	/* Edge trigger: the first stored run is the one before the edge */
	edge_trig = (devc->trig_enable & ~devc->trig_level) != 0;

	e.sdi = sdi;
	e.unitsize = (devc->width == 16) ? 2 : 4;
	e.cap = 64 * 1024;
	e.buf = g_malloc(e.cap * e.unitsize);
	e.fill = 0;
	e.sent = 0;
	e.limit = devc->limit_samples;

	raw = g_malloc(OLBZ_MAX_READ);

	for (off = 0; off < current && more; off += chunk) {
		chunk = MIN(current - off, OLBZ_MAX_READ);
		if (olbz_read_mem(devc, off, raw, chunk) != SR_OK) {
			ret = SR_ERR;
			break;
		}
		for (i = 0; i < chunk / 4 && more; i++) {
			uint32_t w = RL32(raw + 4 * i);
			uint32_t value, count;

			if (devc->width == 16) {
				value = w & 0xffff;
				count = w >> 16;
			} else if (devc->width == 24) {
				value = w & 0xffffff;
				count = w >> 24;
			} else {
				value = w;
				count = 1;
			}

			if (has_trig && !trig_sent && !edge_trig) {
				emit_flush(&e);
				send_trigger(sdi);
				trig_sent = TRUE;
			}
			more = emit_run(&e, value, count);
			if (has_trig && !trig_sent && edge_trig && first) {
				emit_flush(&e);
				send_trigger(sdi);
				trig_sent = TRUE;
			}
			first = FALSE;
		}
	}
	emit_flush(&e);

	sr_info("Sent %" PRIu64 " samples.", e.sent);
	g_free(raw);
	g_free(e.buf);
	return ret;
}
