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

/*
 * Connection string (scan option "conn"):
 *
 *   tcp/<host>/<port>       e.g. tcp/192.168.1.10/7300
 *   tcp-raw/<host>/<port>   what PulseView's "Connect to device" dialog
 *                           produces for "Network (TCP)"
 *   <host>:<port>           (API / PulseView only: sigrok-cli uses ':'
 *                           to separate device options)
 *   <host>                  port 7300
 *
 * The scan result reports the canonical "tcp/<host>/<port>" form.
 */

#include <config.h>
#include <string.h>
#include "protocol.h"

static const uint32_t scanopts[] = {
	SR_CONF_CONN,
};

static const uint32_t drvopts[] = {
	SR_CONF_LOGIC_ANALYZER,
};

static const uint32_t devopts[] = {
	SR_CONF_CONN | SR_CONF_GET,
	SR_CONF_SAMPLERATE | SR_CONF_GET | SR_CONF_SET | SR_CONF_LIST,
	SR_CONF_LIMIT_SAMPLES | SR_CONF_GET | SR_CONF_SET,
	SR_CONF_CONTINUOUS | SR_CONF_SET,
	SR_CONF_TRIGGER_MATCH | SR_CONF_LIST,
	SR_CONF_TEST_MODE | SR_CONF_GET | SR_CONF_SET | SR_CONF_LIST,
};

static const int32_t trigger_matches[] = {
	SR_TRIGGER_ZERO,
	SR_TRIGGER_ONE,
	SR_TRIGGER_RISING,
	SR_TRIGGER_FALLING,
};

static const char *test_modes[] = {
	"off",
	"counter",
};

/*
 * No limit by default: capture until stopped or the DDR buffer is full.
 * PulseView always sets a limit; sigrok-cli --continuous only checks
 * that SR_CONF_CONTINUOUS exists and relies on this default.
 */
#define DEFAULT_LIMIT_SAMPLES   0

static gboolean parse_conn(const char *conn, char **host, char **port)
{
	gchar **parts;
	const char *colon;

	*host = NULL;
	*port = NULL;

	if (!conn || !*conn)
		return FALSE;

	if (g_str_has_prefix(conn, "tcp/") || g_str_has_prefix(conn, "tcp-raw/")) {
		parts = g_strsplit(conn, "/", 3);
		if (g_strv_length(parts) >= 2 && *parts[1]) {
			*host = g_strdup(parts[1]);
			*port = g_strdup((g_strv_length(parts) == 3 && *parts[2]) ?
				parts[2] : OLBZ_DEFAULT_PORT);
		}
		g_strfreev(parts);
		return *host != NULL;
	}

	colon = strrchr(conn, ':');
	if (colon && colon != conn) {
		*host = g_strndup(conn, colon - conn);
		*port = g_strdup(colon[1] ? colon + 1 : OLBZ_DEFAULT_PORT);
	} else {
		*host = g_strdup(conn);
		*port = g_strdup(OLBZ_DEFAULT_PORT);
	}
	return TRUE;
}

static GSList *scan(struct sr_dev_driver *di, GSList *options)
{
	struct sr_dev_inst *sdi;
	struct dev_context *devc;
	struct sr_config *src;
	const char *conn = NULL;
	char *host, *port, *name;
	uint32_t sts, nch, i;
	GSList *l;

	for (l = options; l; l = l->next) {
		src = l->data;
		if (src->key == SR_CONF_CONN)
			conn = g_variant_get_string(src->data, NULL);
	}
	/* Network device: never probe without an explicit address */
	if (!conn)
		return NULL;

	if (!parse_conn(conn, &host, &port)) {
		sr_err("Bad connection string '%s'.", conn);
		return NULL;
	}

	devc = g_malloc0(sizeof(*devc));
	devc->host = host;
	devc->port = port;
	devc->fd = -1;

	if (olbz_connect(devc) != SR_OK)
		goto fail;
	if (olbz_hello(devc) != SR_OK ||
	    olbz_read32(devc, OLBZ_REG_STS, &sts) != SR_OK) {
		olbz_disconnect(devc);
		goto fail;
	}
	olbz_disconnect(devc);

	nch = (sts >> OLBZ_STS_NUM_CH_SHIFT) & OLBZ_STS_NUM_CH_MASK;
	if (nch != 16 && nch != 24 && nch != 32) {
		sr_err("Capture core reports %u channels (expected 16, 24 or 32).", nch);
		goto fail;
	}
	devc->num_channels = nch;
	olbz_init_samplerates(devc);
	devc->samplerate = devc->base_hz;
	devc->limit_samples = DEFAULT_LIMIT_SAMPLES;

	sdi = g_malloc0(sizeof(*sdi));
	sdi->status = SR_ST_INACTIVE;
	sdi->vendor = g_strdup("open-logic-bit");
	sdi->model = g_strdup("Zynq");
	sdi->version = g_strdup_printf("proto %u", OLBZ_PROTO_VERSION);
	sdi->connection_id = g_strdup_printf("tcp/%s/%s", devc->host, devc->port);
	sdi->inst_type = SR_INST_USER;
	sdi->priv = devc;

	for (i = 0; i < nch; i++) {
		name = g_strdup_printf("D%u", i);
		sr_channel_new(sdi, i, SR_CHANNEL_LOGIC, TRUE, name);
		g_free(name);
	}

	sr_info("Found olb-server at %s: %u channels, %u KiB buffer, %u Hz.",
		sdi->connection_id, nch, devc->buf_size / 1024, devc->base_hz);

	return std_scan_complete(di, g_slist_append(NULL, sdi));

fail:
	g_free(devc->host);
	g_free(devc->port);
	g_free(devc);
	return NULL;
}

static void clear_helper(struct dev_context *devc)
{
	olbz_disconnect(devc);
	g_free(devc->host);
	g_free(devc->port);
	devc->host = NULL;
	devc->port = NULL;
}

static int dev_clear(const struct sr_dev_driver *di)
{
	return std_dev_clear_with_callback(di, (std_dev_clear_callback)clear_helper);
}

static int dev_open(struct sr_dev_inst *sdi)
{
	struct dev_context *devc = sdi->priv;

	if (olbz_connect(devc) != SR_OK)
		return SR_ERR;
	if (olbz_hello(devc) != SR_OK) {
		olbz_disconnect(devc);
		return SR_ERR;
	}
	return SR_OK;
}

static int dev_close(struct sr_dev_inst *sdi)
{
	struct dev_context *devc = sdi->priv;

	if (devc->running)
		olbz_write32(devc, OLBZ_REG_CFG, 0);
	devc->running = FALSE;
	olbz_disconnect(devc);
	return SR_OK;
}

static int config_get(uint32_t key, GVariant **data,
	const struct sr_dev_inst *sdi, const struct sr_channel_group *cg)
{
	struct dev_context *devc;

	(void)cg;

	if (!sdi)
		return SR_ERR_ARG;
	devc = sdi->priv;

	switch (key) {
	case SR_CONF_CONN:
		*data = g_variant_new_string(sdi->connection_id);
		break;
	case SR_CONF_SAMPLERATE:
		*data = g_variant_new_uint64(devc->samplerate);
		break;
	case SR_CONF_LIMIT_SAMPLES:
		*data = g_variant_new_uint64(devc->limit_samples);
		break;
	case SR_CONF_TEST_MODE:
		*data = g_variant_new_string(test_modes[devc->test_mode ? 1 : 0]);
		break;
	default:
		return SR_ERR_NA;
	}
	return SR_OK;
}

static int config_set(uint32_t key, GVariant *data,
	const struct sr_dev_inst *sdi, const struct sr_channel_group *cg)
{
	struct dev_context *devc = sdi->priv;
	uint64_t rate;
	int idx;

	(void)cg;

	switch (key) {
	case SR_CONF_SAMPLERATE:
		rate = g_variant_get_uint64(data);
		/* Only base / 1..16 is reachable with the 4-bit divider */
		if (!rate || devc->base_hz % rate ||
		    devc->base_hz / rate < 1 || devc->base_hz / rate > OLBZ_NUM_RATES) {
			sr_err("Sample rate %" PRIu64 " Hz not supported.", rate);
			return SR_ERR_SAMPLERATE;
		}
		devc->samplerate = rate;
		break;
	case SR_CONF_LIMIT_SAMPLES:
		devc->limit_samples = g_variant_get_uint64(data);
		break;
	case SR_CONF_CONTINUOUS:
		/* Until stopped or the DDR buffer is full */
		if (g_variant_get_boolean(data))
			devc->limit_samples = 0;
		break;
	case SR_CONF_TEST_MODE:
		if ((idx = std_str_idx(data, ARRAY_AND_SIZE(test_modes))) < 0)
			return SR_ERR_ARG;
		devc->test_mode = (idx == 1);
		break;
	default:
		return SR_ERR_NA;
	}
	return SR_OK;
}

static int config_list(uint32_t key, GVariant **data,
	const struct sr_dev_inst *sdi, const struct sr_channel_group *cg)
{
	struct dev_context *devc;

	switch (key) {
	case SR_CONF_SCAN_OPTIONS:
	case SR_CONF_DEVICE_OPTIONS:
		return STD_CONFIG_LIST(key, data, sdi, cg, scanopts, drvopts, devopts);
	case SR_CONF_SAMPLERATE:
		if (!sdi)
			return SR_ERR_ARG;
		devc = sdi->priv;
		/* Rates that do not divide the base clock evenly are not listed */
		{
			uint64_t list[OLBZ_NUM_RATES];
			int i, n = 0;
			for (i = 0; i < OLBZ_NUM_RATES; i++)
				if (devc->base_hz % (uint64_t)(OLBZ_NUM_RATES - i) == 0)
					list[n++] = devc->samplerates[i];
			*data = std_gvar_samplerates(list, n);
		}
		break;
	case SR_CONF_TRIGGER_MATCH:
		*data = std_gvar_array_i32(ARRAY_AND_SIZE(trigger_matches));
		break;
	case SR_CONF_TEST_MODE:
		*data = g_variant_new_strv(ARRAY_AND_SIZE(test_modes));
		break;
	default:
		return SR_ERR_NA;
	}
	return SR_OK;
}

static int dev_acquisition_start(const struct sr_dev_inst *sdi)
{
	if (olbz_start(sdi) != SR_OK)
		return SR_ERR;

	std_session_send_df_header(sdi);
	sr_session_source_add(sdi->session, -1, 0, OLBZ_POLL_MS,
		olbz_receive_data, (void *)sdi);
	return SR_OK;
}

static int dev_acquisition_stop(struct sr_dev_inst *sdi)
{
	int ret;

	/* Stops the core, uploads what was captured, ends the session */
	ret = olbz_finish(sdi);
	sr_session_source_remove(sdi->session, -1);
	std_session_send_df_end(sdi);
	return ret;
}

static struct sr_dev_driver olb_zynq_driver_info = {
	.name = "olb-zynq",
	.longname = "open-logic-bit on Zynq (olb-server)",
	.api_version = 1,
	.init = std_init,
	.cleanup = std_cleanup,
	.scan = scan,
	.dev_list = std_dev_list,
	.dev_clear = dev_clear,
	.config_get = config_get,
	.config_set = config_set,
	.config_list = config_list,
	.dev_open = dev_open,
	.dev_close = dev_close,
	.dev_acquisition_start = dev_acquisition_start,
	.dev_acquisition_stop = dev_acquisition_stop,
	.context = NULL,
};
SR_REGISTER_DEV_DRIVER(olb_zynq_driver_info);
