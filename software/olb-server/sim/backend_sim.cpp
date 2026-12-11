/*
 * olb-server - simulation backend
 *
 * Runs the real gateware (logic_analyzer_axi, Verilator model) instead
 * of the hardware, so the complete chain
 *
 *   sigrok-cli / PulseView -> libsigrok olb-zynq -> TCP -> olb-server -> RTL
 *
 * can be tested on a PC / in CI without a board.
 *
 *   - AXI4-Lite master BFM for register accesses
 *   - S_AXI_HP model: AW/W always ready, data stored in a std::vector
 *     that stands in for the reserved DDR region, B after each burst
 *   - one clock drives both s_axi_aclk and sample_clk_i (100 MHz model)
 *   - probe stimulus generated per sample (see pattern_value())
 *
 * Simulated time only advances while the server talks to the model.
 * Every register read additionally runs cfg->sim_cycles clock cycles,
 * so a client polling the status registers sees the capture progress
 * the same way it would on hardware.
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

#include "Vlogic_analyzer_axi.h"
#include "verilated.h"

#include "olb_backend.h"

namespace {

enum Pattern { PAT_COUNTER, PAT_UART };

struct AwEntry {
	uint32_t addr;
	uint32_t beats;
	uint32_t id;
};

struct Sim {
	VerilatedContext *ctx;
	Vlogic_analyzer_axi *top;

	std::vector<uint32_t> ddr;
	uint32_t ddr_base;
	uint32_t ddr_size;
	unsigned cycles_per_read;
	Pattern pattern;

	uint64_t sample;          /* sample clock cycles since reset */

	/* HP model */
	std::deque<AwEntry> aw_q;
	uint32_t beat_in_burst;
	std::deque<uint32_t> b_q; /* IDs of completed bursts */
	uint64_t bad_writes;

	/* handshake snapshot (taken before each rising edge) */
	bool aw_fire, w_fire, b_fire;
};

Sim *S;

/*-----------------------------------------------------------------
 * Probe stimulus
 *-----------------------------------------------------------------*/
/* UART: 8N1, LSB first, idle high, repeating message */
const char uart_msg[] = "Hello from open-logic-bit on Zynq!\r\n";
const unsigned UART_BIT = 100;       /* samples per bit -> 1 MBd at 100 MHz */
const unsigned UART_GAP = 3000;      /* idle samples between messages */

uint32_t uart_level(uint64_t t)
{
	const unsigned frame = 10 * UART_BIT;
	const unsigned len = sizeof(uart_msg) - 1;
	const uint64_t period = (uint64_t)len * frame + UART_GAP;
	uint64_t p = t % period;

	if (p >= (uint64_t)len * frame)
		return 1;                           /* gap: idle */
	unsigned ch = (unsigned)(p / frame);
	unsigned bit = (unsigned)((p % frame) / UART_BIT);
	if (bit == 0)
		return 0;                           /* start */
	if (bit == 9)
		return 1;                           /* stop */
	return ((unsigned char)uart_msg[ch] >> (bit - 1)) & 1u;
}

uint32_t pattern_value(uint64_t t)
{
	switch (S->pattern) {
	case PAT_UART:
		/* ch0 = UART TX, ch1 = 50 kHz clock, ch2 = message strobe */
		return uart_level(t) |
		       ((uint32_t)((t / 1000) & 1) << 1) |
		       ((uint32_t)((t % 50000) < 10) << 2);
	case PAT_COUNTER:
	default:
		/* bit k toggles every 2^(k+2) samples */
		return (uint32_t)(t >> 2);
	}
}

/*-----------------------------------------------------------------
 * Clocking + HP model
 *-----------------------------------------------------------------*/
void hp_snapshot()
{
	Vlogic_analyzer_axi *t = S->top;

	S->aw_fire = t->m_axi_awvalid && t->m_axi_awready;
	S->w_fire  = t->m_axi_wvalid  && t->m_axi_wready;
	S->b_fire  = t->m_axi_bvalid  && t->m_axi_bready;
}

void hp_update(uint32_t awaddr, uint32_t awlen, uint32_t awid,
	       uint32_t wdata, uint32_t wstrb, bool wlast)
{
	Vlogic_analyzer_axi *t = S->top;

	if (S->b_fire)
		S->b_q.pop_front();

	if (S->aw_fire)
		S->aw_q.push_back(AwEntry{ awaddr, awlen + 1, awid });

	if (S->w_fire) {
		if (S->aw_q.empty()) {
			/* Model requires AW before W; the core always does so */
			std::fprintf(stderr, "sim: W beat without AW\n");
			S->bad_writes++;
		} else {
			AwEntry &a = S->aw_q.front();
			uint32_t addr = a.addr + 4 * S->beat_in_burst;
			if (addr < S->ddr_base || addr - S->ddr_base >= S->ddr_size) {
				S->bad_writes++;
				std::fprintf(stderr, "sim: write outside the buffer 0x%08x\n", addr);
			} else {
				uint32_t &w = S->ddr[(addr - S->ddr_base) / 4];
				for (int i = 0; i < 4; i++)
					if (wstrb & (1u << i))
						w = (w & ~(0xffu << (8 * i))) | (wdata & (0xffu << (8 * i)));
			}
			S->beat_in_burst++;
			bool last = (S->beat_in_burst == a.beats);
			if (last != wlast) {
				S->bad_writes++;
				std::fprintf(stderr, "sim: WLAST mismatch\n");
			}
			if (last) {
				S->b_q.push_back(a.id);
				S->aw_q.pop_front();
				S->beat_in_burst = 0;
			}
		}
	}

	t->m_axi_awready = 1;
	t->m_axi_wready  = 1;
	t->m_axi_bvalid  = !S->b_q.empty();
	t->m_axi_bid     = S->b_q.empty() ? 0 : S->b_q.front();
	t->m_axi_bresp   = 0;
}

/* One full clock cycle. Inputs set by the caller before this call are
 * sampled at the rising edge; the callback-free design keeps the
 * BFMs simple: they read DUT outputs before calling posedge(). */
void posedge()
{
	Vlogic_analyzer_axi *t = S->top;

	/* Values the HP model needs, as seen at this rising edge */
	uint32_t awaddr = t->m_axi_awaddr, awlen = t->m_axi_awlen, awid = t->m_axi_awid;
	uint32_t wdata = t->m_axi_wdata, wstrb = t->m_axi_wstrb;
	bool wlast = t->m_axi_wlast;

	hp_snapshot();
	t->s_axi_aclk = 1;
	t->sample_clk_i = 1;
	t->eval();
	hp_update(awaddr, awlen, awid, wdata, wstrb, wlast);
	S->sample++;
}

void negedge()
{
	Vlogic_analyzer_axi *t = S->top;

	t->probe_i = pattern_value(S->sample);
	t->s_axi_aclk = 0;
	t->sample_clk_i = 0;
	t->eval();
}

void run(unsigned n)
{
	while (n--) {
		posedge();
		negedge();
	}
}

/*-----------------------------------------------------------------
 * AXI4-Lite BFM
 *-----------------------------------------------------------------*/
uint32_t axil_read(uint32_t off)
{
	Vlogic_analyzer_axi *t = S->top;
	uint32_t data = 0;
	bool ar_done = false;

	t->s_axi_araddr = off;
	t->s_axi_arvalid = 1;
	t->s_axi_rready = 1;
	negedge();

	for (unsigned guard = 0; guard < 1000; guard++) {
		bool ar_fire = t->s_axi_arvalid && t->s_axi_arready;
		bool r_fire  = t->s_axi_rvalid && t->s_axi_rready;
		if (r_fire)
			data = t->s_axi_rdata;
		posedge();
		if (ar_fire) {
			t->s_axi_arvalid = 0;
			ar_done = true;
		}
		if (r_fire && ar_done) {
			t->s_axi_rready = 0;
			negedge();
			return data;
		}
		negedge();
	}
	std::fprintf(stderr, "sim: AXI-Lite read 0x%02x timed out\n", off);
	std::exit(2);
}

void axil_write(uint32_t off, uint32_t val)
{
	Vlogic_analyzer_axi *t = S->top;
	bool aw_done = false, w_done = false;

	t->s_axi_awaddr = off;
	t->s_axi_awvalid = 1;
	t->s_axi_wdata = val;
	t->s_axi_wstrb = 0xf;
	t->s_axi_wvalid = 1;
	t->s_axi_bready = 1;
	negedge();

	for (unsigned guard = 0; guard < 1000; guard++) {
		bool aw_fire = t->s_axi_awvalid && t->s_axi_awready;
		bool w_fire  = t->s_axi_wvalid && t->s_axi_wready;
		bool b_fire  = t->s_axi_bvalid && t->s_axi_bready;
		posedge();
		if (aw_fire) { t->s_axi_awvalid = 0; aw_done = true; }
		if (w_fire)  { t->s_axi_wvalid = 0;  w_done = true; }
		if (b_fire && aw_done && w_done) {
			t->s_axi_bready = 0;
			negedge();
			return;
		}
		negedge();
	}
	std::fprintf(stderr, "sim: AXI-Lite write 0x%02x timed out\n", off);
	std::exit(2);
}

/*-----------------------------------------------------------------
 * Backend interface
 *-----------------------------------------------------------------*/
int sim_open(struct olb_backend *b, const struct olb_config *cfg)
{
	S = new Sim();
	S->ctx = new VerilatedContext;
	S->top = new Vlogic_analyzer_axi{ S->ctx };
	S->ddr.assign(cfg->buf_size / 4, 0xdeadbeefu);
	S->ddr_base = cfg->buf_base;
	S->ddr_size = cfg->buf_size;
	S->cycles_per_read = cfg->sim_cycles;
	S->sample = 0;
	S->beat_in_burst = 0;
	S->bad_writes = 0;

	std::string p = cfg->sim_pattern ? cfg->sim_pattern : "counter";
	if (p == "counter")
		S->pattern = PAT_COUNTER;
	else if (p == "uart")
		S->pattern = PAT_UART;
	else {
		std::fprintf(stderr, "sim: unknown pattern '%s'\n", p.c_str());
		return -1;
	}

	Vlogic_analyzer_axi *t = S->top;
	t->s_axi_aclk = 0;
	t->sample_clk_i = 0;
	t->ext_clk_i = 0;
	t->s_axi_aresetn = 0;
	t->s_axi_awvalid = 0;
	t->s_axi_wvalid = 0;
	t->s_axi_bready = 0;
	t->s_axi_arvalid = 0;
	t->s_axi_rready = 0;
	t->m_axi_arready = 1;
	t->m_axi_rvalid = 0;
	t->eval();
	run(20);
	t->s_axi_aresetn = 1;
	run(20);

	b->priv = S;
	std::fprintf(stderr, "sim: model ready, pattern '%s', %u cycles per poll\n",
		     p.c_str(), S->cycles_per_read);
	return 0;
}

void sim_close(struct olb_backend *b)
{
	if (S->bad_writes)
		std::fprintf(stderr, "sim: %llu bad HP writes\n",
			     (unsigned long long)S->bad_writes);
	S->top->final();
	delete S->top;
	delete S->ctx;
	delete S;
	S = nullptr;
	b->priv = nullptr;
}

uint32_t sim_rd32(struct olb_backend *, uint32_t off)
{
	/* Let time pass between polls, like on real hardware */
	run(S->cycles_per_read);
	return axil_read(off);
}

void sim_wr32(struct olb_backend *, uint32_t off, uint32_t val)
{
	axil_write(off, val);
}

int sim_mem_read(struct olb_backend *, uint32_t phys, void *dst, uint32_t len)
{
	if (phys < S->ddr_base || phys - S->ddr_base + len > S->ddr_size)
		return -1;
	std::memcpy(dst, &S->ddr[(phys - S->ddr_base) / 4], len);
	return 0;
}

} // namespace

extern "C" {
struct olb_backend olb_backend_sim = {
	"sim",
	sim_open,
	sim_close,
	sim_rd32,
	sim_wr32,
	sim_mem_read,
	nullptr,
};
}

/* Verilator needs this symbol when $time is referenced */
double sc_time_stamp() { return 0; }
