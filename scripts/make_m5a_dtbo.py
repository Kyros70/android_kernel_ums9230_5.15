#!/usr/bin/env python3
"""Make a flashable M5A dtbo_a.img from ANY overlay .dtbo (ours, Seuj's CI, ...).

  python3 make_m5a_dtbo.py --stock dtbo.img --overlay ums9230-m5a-overlay.dtbo --out dtbo_a.img

Keeps the STOCK table (every entry has its own sprd,sc-id; LK relies on that) and replaces only entry 1
(id 0x1100, sc-id "ums9230 1h10 1000"), then pads to the 8 MiB partition with the stock vbmeta block and a corrected AVB footer.
Flash with:  fastboot flash dtbo_a dtbo_a.img   (or write it to the dtbo partition from recovery)
"""
import argparse, os, re, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import avbfoot, dtbo_tools

ap = argparse.ArgumentParser()
ap.add_argument("--stock", required=True, help="stock M5A dtbo.img")
ap.add_argument("--overlay", required=True, help="the new overlay .dtbo for the 1H10 board")
ap.add_argument("--out", required=True)
ap.add_argument("--index", type=int, default=1)
a = ap.parse_args()
stock = open(a.stock, "rb").read()
ov = open(a.overlay, "rb").read()
if ov[:4] != b"\xd0\x0d\xfe\xed": sys.exit("overlay is not a plain DTB/DTBO blob (expected magic d00dfeed)")
need = [b"ums9230 1h10 1000", b"sprd,ums9230-1h10"]
for n in need:
    if n not in ov: print(f"WARNING: overlay does not contain {n.decode()!r} - LK will not match it")
new = dtbo_tools.replace_entry(stock[:dtbo_tools.payload_size(stock)], a.index, ov)
img = avbfoot.restamp(new, stock, 8388608)
open(a.out, "wb").write(img)
t = dtbo_tools.parse(new)
print(f"{a.out}: {len(img)} bytes, table {len(new)} bytes, {len(t['ents'])} entries, entry {a.index} replaced ({len(ov)} bytes)")
