#!/usr/bin/env bash
# Run from the repository root with Verilator 5 and a C++ compiler.
set -eu
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
printf '%s\n' '`define BUILD_DATE "SIM"' > "$build/build_id.v"

# PS2DIV is zero here. The template references these names outside the
# disabled PS/2 generate block. Declare them for strict Verilator scoping.
sed '/wire        io_strobe=/i\
reg kbd_we, kbd_rd, mouse_we, mouse_rd;\
reg [7:0] kbd_data, mouse_data;\
wire [8:0] kbd_data_host, mouse_data_host;' template/sys/hps_io.sv > "$build/hps_io.sv"

"${VERILATOR:-verilator}" --binary --timing --output-split 0 --top-module tb_boot \
  --Mdir "$build/obj" -I"$build" -Irtl/cpu -DMISTER_CHAMELEON96 -DC65_NO_SID \
  -Wno-fatal -Wno-BLKANDNBLK -Wno-WIDTH -Wno-PINMISSING -Wno-TIMESCALEMOD -Wno-CASEINCOMPLETE \
  "$build/hps_io.sv" template/sys/{gamma_corr,video_freezer}.sv C65.sv rtl/ch96_memory.sv \
  rtl/{c65_core,cpu/cpu4510,vic3,dma_f018,f011,c65_uart,c65_keyboard,dpram}.sv \
  rtl/{m65_math,m65_rtc,m65_hyp,m65_sdc,m65_eth,hyp_ram,m65_audio,c65_norom,c65_video_mixer}.sv \
  rtl/{c1351,mos6526_8520,c65_scandoubler}.v sim/ch96/tb_boot.sv
"$build/obj/Vtb_boot"
