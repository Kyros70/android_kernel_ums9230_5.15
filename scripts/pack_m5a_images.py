#!/usr/bin/env python3
"""Pack flashable M5A images from a build's dist/ and the STOCK M5A boot/vendor_boot.

boot_a.img        stock M5A boot.img with the kernel replaced by dist/boot/Image (stock ramdisk kept)
vendor_boot_a.img stock M5A vendor_boot.img with /lib/modules replaced by dist/modules/vendor_boot/*
                  and the DTB section replaced by dist/dtb/dtb-vendor_boot.img
dtbo_a.img        dist/dtbo/dtbo-m5a-multi.img (stock table ids, index 1 = 0x1100)
vendor_dlkm_a.img dist/vendor_dlkm/vendor_dlkm.img (EROFS)
"""
import argparse, os, shutil, struct, subprocess, sys, hashlib, glob
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import avbfoot, dtbo_tools

PART_SIZES = {"boot": 67108864, "vendor_boot": 104857600, "dtbo": 8388608}   # M5A partitions (stock dumps / recovery tree)

def restamp_file(path, stock_path, part, payload_size_fn):
    """pad to the exact partition size and give it the stock signed vbmeta block + a corrected AVB footer,
    exactly like magiskboot / the KyroKernel zip (the bootloader sizes the image from that footer)"""
    img = open(path, "rb").read(); stock = open(stock_path, "rb").read()
    n = payload_size_fn(img)
    open(path, "wb").write(avbfoot.restamp(img[:n], stock, PART_SIZES[part]))

def al(n, a): return (n + a - 1) // a * a
def pad(b, a): return b + b"\0" * (al(len(b), a) - len(b))

def pack_boot(stock, image, out):
    d = open(stock, "rb").read()
    assert d[:8] == b"ANDROID!"
    ver = struct.unpack_from("<I", d, 40)[0]
    assert ver >= 3, "expected boot header v3/v4"
    page = 4096
    ks, rs = struct.unpack_from("<II", d, 8)
    ramdisk = d[page + al(ks, page): page + al(ks, page) + rs]
    kernel = open(image, "rb").read()
    hdr = bytearray(d[:page])
    struct.pack_into("<I", hdr, 8, len(kernel))
    if ver >= 4:
        struct.pack_into("<I", hdr, 1580, 0)      # boot signature size: verification is disabled in vbmeta
    new = bytes(hdr) + pad(kernel, page) + pad(ramdisk, page)
    open(out, "wb").write(new)
    return len(kernel), rs

def newc_parse(cpio):
    ents = []; pos = 0
    while True:
        h = cpio[pos:pos + 110]
        assert h[:6] == b"070701", hex(pos)
        f = [int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13)]
        fsz, nsz = f[6], f[11]
        name = cpio[pos + 110:pos + 110 + nsz - 1].decode()
        ds = al(pos + 110 + nsz, 4)
        data = cpio[ds:ds + fsz]
        ents.append([f, name, data])
        pos = al(ds + fsz, 4)
        if name == "TRAILER!!!": break
    return ents

def newc_emit(ents):
    out = bytearray()
    for f, name, data in ents:
        f = list(f); f[6] = len(data); f[11] = len(name) + 1
        out += b"070701" + b"".join(b"%08X" % x for x in f)
        nb = name.encode() + b"\0"
        out += nb + b"\0" * (al(110 + len(nb), 4) - 110 - len(nb))
        out += data + b"\0" * (al(len(data), 4) - len(data))
    out += b"\0" * ((-len(out)) % 256)
    return bytes(out)

def pack_vendor_boot(stock, modules_dir, dtb_img, out):
    d = bytearray(open(stock, "rb").read())
    assert d[:8] == b"VNDRBOOT"
    page = struct.unpack_from("<I", d, 12)[0]
    ors = struct.unpack_from("<I", d, 24)[0]
    hs, dtbs = struct.unpack_from("<II", d, 2096)
    ver = struct.unpack_from("<I", d, 8)[0]
    o = al(hs, page)
    rd = bytes(d[o:o + ors]); o_dtb = o + al(ors, page)
    o_tab = o_dtb + al(dtbs, page)
    ts = struct.unpack_from("<I", d, 2112)[0] if ver >= 4 else 0
    tab = bytearray(d[o_tab:o_tab + ts]); o_bc = o_tab + al(ts, page)
    bcs = struct.unpack_from("<I", d, 2124)[0] if ver >= 4 else 0
    bc = bytes(d[o_bc:o_bc + bcs])
    # ramdisk: lz4 legacy -> newc
    open("/tmp/_rd.lz4", "wb").write(rd)
    cpio = subprocess.run(["lz4", "-dc", "/tmp/_rd.lz4"], capture_output=True, check=True).stdout
    ents = newc_parse(cpio)
    tmpl = next(e for e in ents if e[1].startswith("lib/modules/") and e[1].endswith(".ko"))
    ino = max(e[0][0] for e in ents) + 1
    keep = [e for e in ents if not (e[1].startswith("lib/modules/") and e[1] != "lib/modules") and e[1] != "TRAILER!!!"]
    trailer = [e for e in ents if e[1] == "TRAILER!!!"]
    new = []
    for p in sorted(glob.glob(os.path.join(modules_dir, "*"))):
        if not os.path.isfile(p): continue
        f = list(tmpl[0]); f[0] = ino; ino += 1
        new.append([f, "lib/modules/" + os.path.basename(p), open(p, "rb").read()])
    cpio2 = newc_emit(keep + new + trailer)
    open("/tmp/_rd2.cpio", "wb").write(cpio2)
    subprocess.run(["lz4", "-l", "-9", "-f", "/tmp/_rd2.cpio", "/tmp/_rd2.lz4"], check=True, capture_output=True)
    rd2 = open("/tmp/_rd2.lz4", "rb").read()
    dtb2 = open(dtb_img, "rb").read()
    hdr = bytearray(d[:hs])
    cmd = bytes(hdr[28:28 + 2048]).split(b"\0")[0].decode()
    for flag in ("panic=5", "ignore_loglevel"):
        if flag.split("=")[0] not in cmd: cmd += " " + flag
    hdr[28:28 + 2048] = cmd.encode().ljust(2048, b"\0")
    struct.pack_into("<I", hdr, 24, len(rd2))
    struct.pack_into("<I", hdr, 2100, len(dtb2))
    if ver >= 4 and ts: struct.pack_into("<I", tab, 0, len(rd2))
    res = pad(bytes(hdr), page) + pad(rd2, page) + pad(dtb2, page) + pad(bytes(tab), page) + pad(bc, page)
    open(out, "wb").write(res)
    return len(new), len(keep), len(rd2)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--stock-boot", required=True); ap.add_argument("--stock-vendor-boot", required=True); ap.add_argument("--stock-dtbo", required=True)
    ap.add_argument("--dist", required=True); ap.add_argument("--out", required=True)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    ks, rs = pack_boot(a.stock_boot, f"{a.dist}/boot/Image", f"{a.out}/boot_a.img")
    print(f"boot_a.img: kernel {ks} bytes, stock ramdisk {rs} bytes kept")
    n, kept, rdsz = pack_vendor_boot(a.stock_vendor_boot, f"{a.dist}/modules/vendor_boot", f"{a.dist}/dtb/dtb-vendor_boot.img", f"{a.out}/vendor_boot_a.img")
    print(f"vendor_boot_a.img: {n} module/metadata files injected, {kept} stock ramdisk entries kept, ramdisk {rdsz} bytes")
    restamp_file(f"{a.out}/boot_a.img", a.stock_boot, "boot", avbfoot.boot_payload_size)
    restamp_file(f"{a.out}/vendor_boot_a.img", a.stock_vendor_boot, "vendor_boot", avbfoot.vendor_boot_payload_size)
    # dtbo: the STOCK table (distinct sc-id per entry, which LK relies on) with only entry 1 (id 0x1100, "1h10 1000") replaced
    stock_dtbo = open(a.stock_dtbo, "rb").read()
    new_dtbo = dtbo_tools.replace_entry(stock_dtbo[:dtbo_tools.payload_size(stock_dtbo)], 1,
                                        open(f"{a.dist}/dtbo/ums9230-m5a-overlay.dtbo", "rb").read())
    open(f"{a.out}/dtbo_a.img", "wb").write(avbfoot.restamp(new_dtbo, stock_dtbo, PART_SIZES["dtbo"]))
    src = f"{a.dist}/vendor_dlkm/vendor_dlkm.img"
    if os.path.exists(src): shutil.copy(src, f"{a.out}/vendor_dlkm_a.img")
    else: print("WARNING: missing", src)
    with open(f"{a.out}/SHA256SUMS.txt", "w") as f:
        for p in sorted(glob.glob(f"{a.out}/*.img")):
            f.write(hashlib.sha256(open(p, "rb").read()).hexdigest() + "  " + os.path.basename(p) + "\n")
    open(f"{a.out}/FLASH.txt", "w").write("""M5A 5.15 images (slot a). UNTESTED on hardware. Keep your M5A PAC dump to restore.

boot_a / vendor_boot_a / dtbo_a are padded to the EXACT partition size (64 MiB / 100 MiB / 8 MiB) with the stock signed
vbmeta block and a corrected AVB footer (same as magiskboot/KyroKernel): the bootloader reads the image size from it.

  fastboot getvar current-slot          (must be a)
  fastboot flash boot_a        boot_a.img
  fastboot flash vendor_boot_a vendor_boot_a.img
  fastboot flash dtbo_a        dtbo_a.img
  (vbmeta: leave as you already have it - disabled)
  fastboot reboot fastboot
  fastboot flash vendor_dlkm_a vendor_dlkm_a.img     (logical partition in super)
  fastboot reboot
""")
if __name__ == "__main__": main()
