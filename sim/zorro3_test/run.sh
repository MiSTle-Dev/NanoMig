#!/bin/sh
# Zorro III fast ram test: NanoMig (68020 + MC68881, cpu cache), the real
# sdram controller and a 32MB sdram model. The test rom walks the autoconfig
# chain like expansion.library does, then checks that every ram area has its
# own memory cells, that nothing answers outside the boards, misaligned
# accesses across the boards, code and stack in Zorro III ram and fpu operands.
#
# needs: verilator, ghdl, m68k-linux-gnu binutils
set -e
cd "$(dirname "$0")"
S=../../src
O=${O:-obj}
mkdir -p $O
O=$(cd $O && pwd)

m68k-linux-gnu-as -m68020 -m68881 --defsym FPU=1 boot.s -o $O/boot.o
m68k-linux-gnu-ld -Ttext=0xf80000 $O/boot.o -o $O/boot.elf
m68k-linux-gnu-objcopy -O binary -j .text $O/boot.elf $O/boot.bin

ghdl --synth --latches --std=08 -fsynopsys --workdir=$O -gSR_Read=2 -gVBR_Stackframe=2 \
  -gextAddr_Mode=2 -gMUL_Mode=2 -gDIV_Mode=2 -gBitField=2 -gBarrelShifter=1 -gMUL_Hardware=1 \
  --out=verilog $S/tg68k/TG68K_Pack.vhd $S/tg68k/TG68K_ALU.vhd $S/tg68k/TG68KdotC_Kernel.vhd \
  -e TG68KdotC_Kernel > $O/tg68k.v 2> $O/ghdl.log

# minimig and fpu sources as listed in the diamond project
P=$S/lattice/icepi-zero/nanomig_xl_fpu_32mb.ldf
F=$(grep -o 'Source name="\.\./\.\./[^"]*' $P | sed 's#.*="../../#../../src/#' |
  grep -E '/(nanomig\.v|minimig/|minimig-aga/|m68881/|tg68k/tg68k_fpu)')
verilator --cc --exe --build -O3 -CFLAGS -O2 -j 4 --Mdir $O/v --top-module tb \
  -Wno-fatal -Wno-lint -Wno-style -Wno-LATCH -Wno-UNOPTFLAT -Wno-MULTIDRIVEN -Wno-BLKANDNBLK \
  --no-timing --x-assign fast -DINFER_DPRAM -DENABLE_TG68K -DENABLE_AGA -DENABLE_RAM32 \
  -DENABLE_CACHE -DCHIPRAM_CACHE -DENABLE_FPU -DENABLE_IDE -DENABLE_TURBO -DENABLE_Z3 -DENABLE_Z3_32MB \
  -I$S/minimig-aga -I$S/m68881 tb.sv $S/misc/sdram.sv $F $S/minimig-aga/dpram_be_1024x16.v \
  $O/tg68k.v $PWD/main.cpp > $O/verilator.log 2>&1 || { grep -i -A4 error $O/verilator.log; exit 1; }

# turbo cpu32 fastmem cpu cacr
xargs -P4 -L1 $O/v/Vtb $O/boot.bin <<EOF
7 1 3 3 1
7 1 0 3 1
7 0 3 3 1
7 1 3 0 0
EOF
# 8MB Zorro II + 20MB Zorro III / Zorro III only / 24 bit 68020 and
# 68000: Zorro II only. FULL=1 adds slower runs without cache and turbo
[ -z "$FULL" ] || xargs -P4 -L1 $O/v/Vtb $O/boot.bin <<EOF
7 1 3 3 0
0 1 3 3 1
EOF
echo "all passed"
