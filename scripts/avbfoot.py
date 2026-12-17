"""Re-create the AVB footer exactly the way magiskboot (and so the KyroKernel zip) leaves it.

Stock images are:  payload | zero pad to 4 KiB | <stock signed vbmeta blob> | zeros | 64-byte 'AVBf' footer
magiskboot keeps the signed stock vbmeta blob byte for byte and only rewrites original_image_size (and the blob's
page-aligned offset). The Unisoc bootloader sizes boot / vendor_boot / dtbo from this footer, so we do the same for
every image we write: padded to the exact partition size, footer at the very end.
"""
import struct

FOOTER_MAGIC = b"AVBf"

def align(n, a=4096): return (n + a - 1) // a * a

def stock_blob(stock):
    ft = stock[-64:]
    if ft[:4] != FOOTER_MAGIC: raise ValueError("stock image has no AVBf footer")
    vmaj, vmin, orig, vofs, vsz = struct.unpack(">IIQQQ", ft[4:36])
    return stock[vofs:vofs + vsz], (vmaj, vmin)

def boot_payload_size(img):
    """size of an ANDROID! boot (v3/v4) image's payload, from its header"""
    pg = 4096
    ks, rs = struct.unpack_from("<II", img, 8)
    ver = struct.unpack_from("<I", img, 40)[0]
    sig = struct.unpack_from("<I", img, 1580)[0] if ver >= 4 else 0
    return pg + align(ks, pg) + align(rs, pg) + align(sig, pg)

def vendor_boot_payload_size(img):
    ps = struct.unpack_from("<I", img, 12)[0]
    hs, dtbs = struct.unpack_from("<II", img, 2096)
    vrs = struct.unpack_from("<I", img, 24)[0]
    ver = struct.unpack_from("<I", img, 8)[0]
    ts = struct.unpack_from("<I", img, 2112)[0] if ver >= 4 else 0
    bcs = struct.unpack_from("<I", img, 2124)[0] if ver >= 4 else 0
    return align(hs, ps) + align(vrs, ps) + align(dtbs, ps) + align(ts, ps) + align(bcs, ps)

def dtbo_payload_size(img):
    magic, total = struct.unpack(">II", img[:8])
    if magic != 0xd7b7ab1e: raise ValueError("not a DTBO table")
    return total

def restamp(payload, stock, part_size):
    """payload: raw image bytes (no footer); stock: the stock partition image of the same kind; -> partition-sized image"""
    blob, (vmaj, vmin) = stock_blob(stock)
    vo = align(len(payload))
    end = vo + len(blob)
    if end + 64 > part_size: raise ValueError("image + vbmeta + footer exceed the partition")
    footer = FOOTER_MAGIC + struct.pack(">IIQQQ", vmaj, vmin, len(payload), vo, len(blob)).ljust(60, b"\0")
    out = bytearray(part_size)
    out[:len(payload)] = payload
    out[vo:end] = blob
    out[part_size - 64:] = footer
    return bytes(out)
