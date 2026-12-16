#!/usr/bin/env python3
"""Build a TWRP-flashable AnyKernel3 zip for the M5A 5.15 build.

Inputs (from the build's dist/): boot/Image, dtb/dtb-vendor_boot.img, dtbo/dtbo-m5a-multi.img,
vendor_dlkm/vendor_dlkm.img, modules/vendor_boot/*.  AK3 base (osm0sis/AnyKernel3) supplies update-binary
and tools/ (magiskboot, lptools_static, httools_static, busybox).
"""
import argparse, glob, os, shutil, stat, subprocess, sys, tempfile, zipfile

ap = argparse.ArgumentParser()
ap.add_argument("--dist", required=True)
ap.add_argument("--ak3", required=True, help="checkout of osm0sis/AnyKernel3")
ap.add_argument("--out", required=True, help="output zip path")
a = ap.parse_args()
here = os.path.dirname(os.path.abspath(__file__))

payload = {
    "Image": f"{a.dist}/boot/Image",
    "m5a_dtb.img": f"{a.dist}/dtb/dtb-vendor_boot.img",
    "dtbo.img": f"{a.dist}/dtbo/dtbo-m5a-multi.img",
    "vendor_dlkm.img": f"{a.dist}/vendor_dlkm/vendor_dlkm.img",
}
for name, src in payload.items():
    if not os.path.isfile(src):
        sys.exit(f"missing {src}")
mods = sorted(p for p in glob.glob(f"{a.dist}/modules/vendor_boot/*") if os.path.isfile(p))
if not mods:
    sys.exit("no modules in dist/modules/vendor_boot")
for need in ("META-INF/com/google/android/update-binary", "tools/magiskboot", "tools/lptools_static"):
    if not os.path.exists(os.path.join(a.ak3, need)):
        sys.exit(f"AK3 base is missing {need}")

# dtbo: pad to the 8 MiB partition with a fresh AVB footer (the bootloader sizes it from the footer)
tmpd = tempfile.mkdtemp()
dtbo_stamped = os.path.join(tmpd, "dtbo.img")
shutil.copy(payload["dtbo.img"], dtbo_stamped)
subprocess.run(["sh", os.path.join(here, "ak3", "ak3_avbfooter"), dtbo_stamped, "dtbo", "8388608"], check=True)
payload["dtbo.img"] = dtbo_stamped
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
    add(os.path.join(here, "ak3", "anykernel.sh"), "anykernel.sh")
    add(os.path.join(here, "ak3", "m5a-lib.sh"), "m5a-lib.sh")
    add(os.path.join(here, "ak3", "ak3_avbfooter"), "tools/ak3_avbfooter")
    for arc, src in payload.items(): add(src, arc)
    for m in mods: add(m, "m5a_modules/vendor_boot/" + os.path.basename(m))
print(f"{a.out}: {n} files, {os.path.getsize(a.out)/1048576:.1f} MiB ({len(mods)} vendor_boot module/metadata files)")
