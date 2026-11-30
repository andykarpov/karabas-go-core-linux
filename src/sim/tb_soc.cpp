// Ф1 Verilator testbench of src/rtl/lx_soc.v on a C++ model of the SDRAM pins (from core-maximite tb_rtl.cpp).
//
// The files go into the SDRAM model before the start (--pre file@offset), or through the loader of lx_soc
// (--ld kind:slot:file@offset: a byte per LD_WR as kg_mcu2 sends them, waiting for LD_READY); at the end of the
// loads a kind 2 slot 0 load (the kernel) must have been seen, else the CPU stays in reset (--kernel-pre marks
// a preloaded kernel with an empty kind 2 load).
// Console bytes: printed; --stop "text" ends the run when the output has it; --stdin file sends bytes after
// the first output line once the CPU runs.
//   SDRAM model: commands at the rising edge, CAS latency 2, DQM on writes; checks: READ / WRITE to a closed
//   bank, tRCD / tRP < 2, ACTIVE to an open bank, REFRESH with a bank open, refresh interval > 7.8 us.
//
// Ф8: a model of the SRAM pins (lx_sram: the frame); --shot f.ppm writes frame lines 0..479 (YOFF not applied) through
// the palette of rtl/xterm256.hex (the colours the driver sets are not seen) as a 640x480 PPM;
// --keys "hex ..." sends keyboard bytes (set 2) after the stop text / the end of the console input, one per 20000 clocks,
// and the run goes on for --after Mcycles more.
//
// usage: tb_soc [--pre f@0xOFF]... [--ld k:s:f@0xOFF]... [--kernel-pre] [--max Mcycles] [--stop text] [--stdin f]
//               [--shot f.ppm] [--keys "hex ..."] [--after Mcycles]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <algorithm>
#include "Vlx_soc.h"
#include "verilated.h"

static const uint32_t SDRAM_SIZE = 32u << 20;
static std::vector<uint8_t> sdram(SDRAM_SIZE);

static bool read_file(const char *path, std::vector<uint8_t> &out) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return false; }
    int c; out.clear();
    while ((c = fgetc(f)) != EOF) out.push_back((uint8_t)c);
    fclose(f);
    return true;
}

struct Load { int kind, slot; std::vector<uint8_t> data; uint32_t off; };

int main(int argc, char **argv) {
    uint64_t max_cycles = 50ull * 1000 * 1000;
    std::string stop;
    std::vector<Load> loads;
    std::string input;
    bool kernel_pre = false;
    const char *shot = 0;
    std::vector<uint8_t> keys;
    uint64_t after = 0;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--max") max_cycles = strtoull(argv[++i], 0, 10) * 1000000ull;
        else if (a == "--stop") stop = argv[++i];
        else if (a == "--kernel-pre") kernel_pre = true;
        else if (a == "--shot") shot = argv[++i];
        else if (a == "--after") after = strtoull(argv[++i], 0, 10) * 1000000ull;
        else if (a == "--keys") { char *e = argv[++i]; while (*e) { long v = strtol(e, &e, 16); keys.push_back((uint8_t)v); while (*e == ' ' || *e == ',') e++; } }
        else if (a == "--stdin") { std::vector<uint8_t> d; if (!read_file(argv[++i], d)) return 2; input.assign(d.begin(), d.end()); }
        else if (a == "--pre" || a == "--ld") {
            std::string s = argv[++i];
            size_t at = s.rfind('@');
            if (at == std::string::npos) { fprintf(stderr, "%s: file@offset\n", s.c_str()); return 2; }
            uint32_t off = (uint32_t)strtoul(s.c_str() + at + 1, 0, 0);
            Load l = { 0, 0, {}, off };
            std::string path = s.substr(0, at);
            if (a == "--ld") {
                size_t c1 = path.find(':'), c2 = path.find(':', c1 + 1);
                l.kind = atoi(path.substr(0, c1).c_str()); l.slot = atoi(path.substr(c1 + 1, c2 - c1 - 1).c_str());
                path = path.substr(c2 + 1);
            }
            if (!read_file(path.c_str(), l.data)) return 2;
            if (a == "--pre") {
                if (off + l.data.size() > SDRAM_SIZE) { fprintf(stderr, "%s too big\n", path.c_str()); return 2; }
                memcpy(&sdram[off], l.data.data(), l.data.size());
                fprintf(stderr, "pre %s: %zu bytes at 0x%x\n", path.c_str(), l.data.size(), off);
            } else loads.push_back(l);
        } else { fprintf(stderr, "unknown %s\n", a.c_str()); return 2; }
    }
    if (kernel_pre) loads.push_back({ 2, 0, {}, 0 });

    Verilated::commandArgs(argc, argv);
    Vlx_soc *t = new Vlx_soc;
    t->reset = 1;
    t->ld_kind = 0; t->ld_slot = 0; t->ld_active = 0; t->ld_addr = 0; t->ld_data = 0; t->ld_wr = 0;
    t->con_in_data = 0; t->con_in_wr = 0; t->con_out_full = 0;
    t->kbd_code = 0; t->kbd_wr = 0; t->clk_pix = 0; t->esp_rxd = 1;
    t->sdc_img_mounted = 0; t->sdc_img_size = 0; t->img_wp = 0; t->sdc_busy = 0; t->sdc_done = 0; t->sdc_error = 0;
    t->sdc_byte_in_strobe = 0; t->sdc_byte_addr = 0; t->sdc_byte_in_data = 0;
    t->rtc_do = 0;
    t->sdr_dq_i = 0;
    std::vector<uint16_t> sram(1 << 21, 0);
    uint8_t we_prev = 3;

    bool open[4] = {false, false, false, false};
    uint32_t row[4] = {0, 0, 0, 0};
    int64_t act_at[4] = {-100, -100, -100, -100}, pre_at[4] = {-100, -100, -100, -100};
    struct Rd { int64_t at; uint32_t addr; };
    std::vector<Rd> rd;
    int64_t last_ref = 0;
    int errors = 0;
    uint64_t cyc = 0, run_at = 0;
    auto err = [&](const char *m, int b) {
        if (errors++ < 20) fprintf(stderr, "SDRAM %s bank %d at cycle %llu\n", m, b, (unsigned long long)cyc);
    };

    for (int i = 0; i < 16; i++) { t->clk = 0; t->eval(); t->clk = 1; t->eval(); }
    t->reset = 0;

    // the loader: idle 100 clocks, then each load: active 4 clocks, its bytes (one LD_WR per byte when LD_READY,
    // the next one 2 clocks later at the earliest), active 4 clocks more, idle 20 clocks
    size_t ld_i = 0, ld_pos = 0; int ld_phase = 0, ld_wait = 100;
    std::string out;
    size_t in_pos = 0; int in_wait = 0; bool done = false; int rc = 1;
    bool stop_seen = false; uint64_t end_at = max_cycles; size_t key_pos = 0; int key_wait = 0;
    while (!done && cyc < max_cycles) {
        t->sdr_dq_i = 0xdead;
        for (auto &r : rd) if (cyc == (uint64_t)r.at + 2) { uint16_t v; memcpy(&v, &sdram[r.addr * 2], 2); t->sdr_dq_i = v; }

        t->ld_wr = 0;
        if (ld_i < loads.size()) {
            Load &l = loads[ld_i];
            if (ld_wait > 0) ld_wait--;
            else switch (ld_phase) {
            case 0: t->ld_kind = l.kind; t->ld_slot = l.slot; t->ld_active = 1; ld_wait = 4; ld_phase = 1; ld_pos = 0; break;
            case 1:
                if (ld_pos < l.data.size()) {
                    if (t->ld_ready) { t->ld_addr = l.off + (uint32_t)ld_pos; t->ld_data = l.data[ld_pos++]; t->ld_wr = 1; ld_wait = 1; }
                } else { ld_wait = 4; ld_phase = 2; }
                break;
            case 2: t->ld_active = 0; ld_wait = 20; ld_phase = 0; ld_i++;
                fprintf(stderr, "ld kind %d slot %d: %zu bytes at 0x%x done at cycle %llu\n", l.kind, l.slot, l.data.size(), l.off, (unsigned long long)cyc);
                break;
            }
        }
        t->con_in_wr = 0;
        if (t->cpu_run && !out.empty() && in_pos < input.size() && ++in_wait >= 2000 && t->con_in_ready) {
            in_wait = 0; t->con_in_data = (uint8_t)input[in_pos++]; t->con_in_wr = 1;
        }

        t->kbd_wr = 0;
        if (stop_seen && key_pos < keys.size() && ++key_wait >= 20000) { key_wait = 0; t->kbd_code = keys[key_pos++]; t->kbd_wr = 1; }
        // the SRAM: read data while /OE is low (no delay: functional), a lane written at the rising edge of its /WE
        t->sram_d_i = (t->sram_oe_n != 3) ? sram[t->sram_a & 0x1fffff] : 0xdead;
        bool pe = (cyc % 3) == 0;
        t->clk = 0; if (pe) t->clk_pix = 0; t->eval();
        t->clk = 1; if (pe) t->clk_pix = 1; t->eval();
        {
            uint8_t we = t->sram_we_n & 3;
            uint16_t &m = sram[t->sram_a & 0x1fffff];
            if ((we_prev & 1) == 0 && (we & 1)) m = (m & 0xff00) | (t->sram_d_o & 0x00ff);
            if ((we_prev & 2) == 0 && (we & 2)) m = (m & 0x00ff) | (t->sram_d_o & 0xff00);
            if (we != 3 && t->sram_d_oe_n != 0) err("SRAM /WE without MD driven", 0);
            we_prev = we;
        }
        cyc++;
        if (cyc >= end_at) done = true;
        if (t->cpu_run && !run_at) { run_at = cyc; fprintf(stderr, "CPU runs at cycle %llu\n", (unsigned long long)cyc); }
        if (t->con_out_wr) {
            putchar(t->con_out_data); fflush(stdout);
            out += (char)t->con_out_data;
            if (!stop_seen && !stop.empty() && out.size() >= stop.size() && out.compare(out.size() - stop.size(), stop.size(), stop) == 0) {
                stop_seen = true; rc = 0;
                if (after) end_at = std::min(max_cycles, cyc + after); else done = true;
            }
        }

        uint8_t c = (t->sdr_ras_n << 2) | (t->sdr_cas_n << 1) | t->sdr_we_n;
        int b = t->sdr_ba;
        uint32_t a = t->sdr_a;
        int64_t k = (int64_t)cyc;
        switch (c) {
        case 3:
            if (open[b]) err("ACTIVE to an open bank", b);
            if (k - pre_at[b] < 2) err("tRP", b);
            open[b] = true; row[b] = a; act_at[b] = k; break;
        case 5: case 4: {
            if (!open[b]) { err("READ/WRITE to a closed bank", b); break; }
            if (k - act_at[b] < 2) err("tRCD", b);
            uint32_t addr = ((uint32_t)b << 22) | (row[b] << 9) | (a & 0x1ff);
            if (c == 5) rd.push_back({k, addr});
            else {
                uint16_t v = t->sdr_dq_o;
                if (t->sdr_dq_oe_n != 0) err("WRITE without DQ driven", b);
                if (!(t->sdr_dqm & 1)) sdram[addr * 2] = v & 0xff;
                if (!(t->sdr_dqm & 2)) sdram[addr * 2 + 1] = v >> 8;
            }
            if (a & 0x400) { open[b] = false; pre_at[b] = k + 1; }
            break;
        }
        case 2:
            if (a & 0x400) { for (int i = 0; i < 4; i++) { open[i] = false; pre_at[i] = k; } }
            else { open[b] = false; pre_at[b] = k; }
            break;
        case 1:
            for (int i = 0; i < 4; i++) if (open[i]) err("REFRESH with a bank open", i);
            if (last_ref && k - last_ref > 585 + 600) err("refresh interval", 0);
            last_ref = k; break;
        default: break;
        }
        rd.erase(std::remove_if(rd.begin(), rd.end(), [&](const Rd &r) { return k > r.at + 3; }), rd.end());
    }
    if (shot) {
        // the frame from the SRAM model: byte x of line y = pixel x (even x = the low byte), the palette of xterm256.hex
        uint32_t pal[256] = {0};
        FILE *pf = fopen("../rtl/xterm256.hex", "r");
        for (int i = 0; pf && i < 256; i++) if (fscanf(pf, "%x", &pal[i]) != 1) break;
        if (pf) fclose(pf);
        FILE *pp = fopen(shot, "wb");
        fprintf(pp, "P6 640 480 255\n");
        for (int y = 0; y < 480; y++) for (int x = 0; x < 640; x++) {
            uint16_t h = sram[y * 320 + x / 2];
            uint32_t c = pal[(x & 1) ? h >> 8 : h & 0xff];
            fputc(c >> 16, pp); fputc((c >> 8) & 0xff, pp); fputc(c & 0xff, pp);
        }
        fclose(pp);
    }
    printf("\nEND cycles %llu (cpu from %llu) sdram errors %d%s\n", (unsigned long long)cyc, (unsigned long long)run_at, errors,
           stop.empty() ? "" : (rc ? " STOP TEXT NOT SEEN" : " stop text seen"));
    t->final();
    delete t;
    return (errors || (!stop.empty() && rc)) ? 1 : 0;
}
