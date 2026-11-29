#!/bin/bash
# Ф0.4: ISE build (XST, map -t 2, PAR, trce; no bitgen) of a LiteX-generated gateware dir, retargeted to xc6slx25-2.
#   ise_ref.sh <litex build/<board>/gateware dir> <work dir>
set -eu
SRC=$(cd "${1:?gateware dir}" && pwd); W=${2:?work dir}
mkdir -p "$W" && cp "$SRC"/* "$W"/ && cd "$W"
N=$(basename "$(ls ./*.xst)" .xst)
sed -i 's/^-p xc6slx\(9\|25\)-3-/-p xc6slx25-2-/' "$N.xst"
sed -i "s#$SRC/#$PWD/#" "$N.prj"
grep -q '^-p xc6slx25-2-' "$N.xst" || { echo "no -2 part in $N.xst"; exit 1; }
set --; set +u; source /opt/Xilinx/14.7/ISE_DS/settings64.sh > /dev/null; set -u
echo "JOB-STAGE: xst";  nice -n 19 xst -ifn "$N.xst"
echo "JOB-STAGE: ngdbuild"; nice -n 19 ngdbuild -uc "$N.ucf" "$N.ngc" "$N.ngd"
echo "JOB-STAGE: map";  nice -n 19 map -ol high -t 2 -w -o "${N}_map.ncd" "$N.ngd" "$N.pcf"
echo "JOB-STAGE: par";  nice -n 19 par -ol high -w "${N}_map.ncd" "$N.ncd" "$N.pcf"
echo "JOB-STAGE: trce"; nice -n 19 trce -v 3 -s 2 -n 3 -fastpaths "$N.ncd" -o "$N.twr" "$N.pcf" -ucf "$N.ucf"
grep -E "Number of Slice LUTs|Number of occupied Slices|Number of RAMB16BWERs|Number of RAMB8BWERs" "${N}_map.mrp"
grep -E "Timing errors|Score|constraints met|Minimum period" "$N.twr" | head
