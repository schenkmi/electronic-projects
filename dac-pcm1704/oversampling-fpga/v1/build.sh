#!/bin/sh
# Open source build: yosys, nextpnr-himbaechel (gowin), gowin_pack (apycula).
#   ./build.sh 1     Tang Nano 1K, on-board 27 MHz crystal + PLL  -> onboard_clk.fs
#   ./build.sh 0     Tang Nano 1K, 24.576 MHz oscillator          -> ext_clk.fs
#   ./build.sh uv4   GW1N-UV4QN32C6/I5, 24.576 MHz oscillator     -> uv4.fs
# Tool names can be overridden: YOSYS=yowasp-yosys NEXTPNR=... ./build.sh
set -e
T=${1:-1}
case "$T" in
    1)   OUT=onboard_clk ;;
    0)   OUT=ext_clk ;;
    uv4) OUT=uv4 ;;
    *)   echo "usage: $0 1|0|uv4"; exit 1 ;;
esac
if [ "$T" = uv4 ]; then
    TOP=gw1n_uv4_top;     CST=gw1n_uv4.cst;     DEV=GW1N-UV4QN32C6/I5;  PACK=GW1N-4
    SRC="hq_os_pcm1704.v i2s_rx.v"; PARAM=""
else
    TOP=tang_nano_1k_top; CST=tang_nano_1k.cst; DEV=GW1NZ-LV1QN48C6/I5; PACK=GW1NZ-1
    SRC="gw1n_os_pcm1704.v";        PARAM="chparam -set ONBOARD_CLK $T tang_nano_1k_top;"
fi
${YOSYS:-yosys} -q -p "read_verilog $TOP.v $SRC pcm1704_tx.v; $PARAM \
    synth_gowin -nowidelut -top $TOP -json $OUT.json"
# The Tang Nano 1K is nearly full: placement fails for some seeds, try the next
OK=0
for SEED in 1 2 3 4 5 6 7 8 9 10; do
    if timeout 120 ${NEXTPNR:-nextpnr-himbaechel} --device $DEV --vopt cst=$CST \
        --json $OUT.json --write ${OUT}_pnr.json --freq 24.576 --seed $SEED > $OUT.log 2>&1
    then OK=1; break; fi
    echo "seed $SEED failed: $(grep -m1 ERROR $OUT.log || echo timeout)"
done
[ $OK = 1 ] || { echo "no placement found"; exit 1; }
gowin_pack -d $PACK -o $OUT.fs ${OUT}_pnr.json
grep -E "Max frequency|LUT4:| DFF:|BSRAM:|rPLL:|MULT[0-9X]+:" $OUT.log
