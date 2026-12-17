#!/usr/bin/env python3
"""Build a TWRP-flashable AnyKernel3 zip for the M5A 5.15 build.

Inputs (from the build's dist/): boot/Image, dtb/dtb-vendor_boot.img, dtbo/dtbo-m5a-multi.img,
vendor_dlkm/vendor_dlkm.img, modules/vendor_boot/*.  AK3 base (osm0sis/AnyKernel3) supplies update-binary
and tools/ (magiskboot, lptools_static, httools_static, busybox).
"""
import argparse, glob, os, shutil, stat, sys, tempfile, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import avbfoot, dtbo_tools

ap = argparse.ArgumentParser()
ap.add_argument("--dist", required=True)
ap.add_argument("--ak3", required=True, help="checkout of osm0sis/AnyKernel3")
ap.add_argument("--out", required=True, help="output zip path")
ap.add_argument("--stage", type=int, default=4, help="1 kernel only (your proven KyroKernel flow), 2 +vendor_boot, 3 +dtbo, 4 +vendor_dlkm")
ap.add_argument("--stock-dtbo", help="stock M5A dtbo.img (donor of the signed vbmeta block); required for stage >= 3")
a = ap.parse_args()
here = os.path.dirname(os.path.abspath(__file__))

payload = {"Image": f"{a.dist}/boot/Image"}
if a.stage >= 2: payload["m5a_dtb.img"] = f"{a.dist}/dtb/dtb-vendor_boot.img"
if a.stage >= 3: payload["dtbo.img"] = f"{a.dist}/dtbo/ums9230-m5a-overlay.dtbo"
if a.stage >= 4: payload["vendor_dlkm.img"] = f"{a.dist}/vendor_dlkm/vendor_dlkm.img"
for name, src in payload.items():
    if not os.path.isfile(src):
        sys.exit(f"missing {src}")
mods = sorted(p for p in glob.glob(f"{a.dist}/modules/vendor_boot/*") if os.path.isfile(p)) if a.stage >= 2 else []
if a.stage >= 2 and not mods:
    sys.exit("no modules in dist/modules/vendor_boot")
for need in ("META-INF/com/google/android/update-binary", "tools/magiskboot", "tools/lptools_static"):
    if not os.path.exists(os.path.join(a.ak3, need)):
        sys.exit(f"AK3 base is missing {need}")

# dtbo: the STOCK table with only entry 1 (id 0x1100, sc-id "1h10 1000") replaced, padded to 8 MiB with the stock vbmeta
# block + corrected footer (LK tells entries apart by their sc-id, so a table of identical copies must not be used)
tmpd = tempfile.mkdtemp()
if "dtbo.img" in payload:
    if not a.stock_dtbo: sys.exit("--stock-dtbo is required for stage >= 3")
    stock_dtbo = open(a.stock_dtbo, "rb").read()
    new_dtbo = dtbo_tools.replace_entry(stock_dtbo[:dtbo_tools.payload_size(stock_dtbo)], 1, open(payload["dtbo.img"], "rb").read())
    out_dtbo = os.path.join(tmpd, "dtbo.img")
    open(out_dtbo, "wb").write(avbfoot.restamp(new_dtbo, stock_dtbo, 8388608))
    payload["dtbo.img"] = out_dtbo
os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
if os.path.exists(a.out): os.remove(a.out)
skip_top = {".git", ".github", "README.md", "anykernel.sh", "LICENSE.md", "banner", "modules", "patch", "ramdisk"}
n = 0
with zipfile.ZipFile(a.out, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    def add(path, arc):
        global n
        zi = zipfile.ZipInfo(arc, date_time=(2026, 1, 1, 0, 0, 0))
        zi.external_attr = (stat.S_IFREG | 0o755) << 16
        zi.compress_type = zipfile.ZIP_STORED if arc.endswith((".img", "Image")) and False else zipfile.ZIP_DEFLATED
        with open(path, "rb") as f: z.writestr(zi, f.read())
        n += 1
    for root, dirs, files in os.walk(a.ak3):
        rel = os.path.relpath(root, a.ak3)
        if rel == "." : dirs[:] = [d for d in dirs if d not in skip_top]
        for fn in sorted(files):
            if rel == "." and fn in skip_top: continue
            add(os.path.join(root, fn), os.path.normpath(os.path.join(rel, fn)))
    if a.stage == 1:
        add(os.path.join(here, "ak3", "anykernel_stage1.sh"), "anykernel.sh")
    else:
        add(os.path.join(here, "ak3", "anykernel.sh"), "anykernel.sh")
        add(os.path.join(here, "ak3", "m5a-lib.sh"), "m5a-lib.sh")
        for name, txt in (("stage", str(a.stage)),):
            fp = os.path.join(tmpd, name); open(fp, "w").write(txt + "\n"); add(fp, name)
    for arc, src in payload.items(): add(src, arc)
    for m in mods: add(m, "m5a_modules/vendor_boot/" + os.path.basename(m))
print(f"{a.out}: stage {a.stage}, {n} files, {os.path.getsize(a.out)/1048576:.1f} MiB ({len(mods)} vendor_boot module/metadata files)")
