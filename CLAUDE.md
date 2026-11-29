# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

A Linux core for the Karabas Go, Mini and Mini G boards (Xilinx Spartan-6 XC6SLX25, ISE 14.7, XST): a VexRiscv-SMP
"linux" CPU (rv32ima + MMU, MIT) runs OpenSBI + Linux + a buildroot userland with a text console. The SoC core
(CPU, SDRAM controller, CSRs, UART, timer) is generated once by LiteX (linux-on-litex-vexriscv, BSD-2) and committed as
Verilog; LiteX is not part of `make`. The board glue (kg_mcu, HDMI, OSD) is ours. Docs, in Russian: `docs/PLAN.md`
(survey, decisions, phases, Ф0 measurements). Follow the phases; record a changed decision in PLAN.md.

## Rules of the core

The rules of the other karabas-go cores apply: standard video timing with syncs always present, `FT_CLK_OUT` about
8 MHz on Mini / Mini G, Go `FDC_*` outputs 0 when unused, Mini / Mini G drive T3 (`FLASH_CS_N`) = 0, OSD switch
index = item position unless `"index"`, an OSD value shows 10 characters at most, FL slots 0..7 only, Verilog-2001 for
XST, imported code marked `karabas:`.

- **Ask the user before every check on the board** (and the HDMI capture). Ask before a firmware flash.
- One branch per phase of `docs/PLAN.md`, one PR at its end.
- Heavy builds (ISE, buildroot): `nice -n 19`, `-j 3`, one at a time, through `job run`. Mini G only while working
  on one feature, all boards for a release; map with cost table 2 first.
- Tests and sims run in seconds; longer runs (a Linux boot in Verilator) only after asking.
- GPL: a .kg or release with the kernel / busybox needs the sources (`make legal-info`); ask the user first.

## Memory

The Claude Code memory of this repo is shared with all karabas-go repos: `~/.claude/projects/<this project>/memory`
is a symlink to `../karabas-go-notes` (private repo `andykarpov/karabas-go-notes`). Its `MEMORY.md` is split by repo;
commit and push it after every memory change.
