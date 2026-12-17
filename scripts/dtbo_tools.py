"""Build the M5A DTBO the way the stock one is laid out.

The Unisoc bootloader (LK) tells the DTBO entries apart by the board id AND by the `sprd,sc-id` string inside each
blob (stock has two entries with id 0x1100: sc-id "1h10 1000" and "7h10 1000"). Every stock entry carries its own
sc-id and a table id equal to its internal sprd,board_id. A table made of N copies of one blob breaks that, so we keep
the stock table and replace ONLY the blob of the entry that LK boots on this phone (index 1, id 0x1100, "1h10 1000").
"""
import struct

def parse(payload):
    magic, total, hs, es, cnt, eo, pg, ver = struct.unpack_from(">8I", payload, 0)
    if magic != 0xd7b7ab1e: raise ValueError("not a DTBO table")
    ents = []
    for i in range(cnt):
        sz, off, id_, rev, c0, c1, c2, c3 = struct.unpack_from(">8I", payload, eo + i * es)
        ents.append(dict(id=id_, rev=rev, custom=(c0, c1, c2, c3), blob=payload[off:off + sz]))
    return dict(hs=hs, es=es, eo=eo, pg=pg, ver=ver, ents=ents)

def build(t):
    cnt = len(t["ents"])
    off = t["eo"] + cnt * t["es"]
    table = b""; body = b""
    for e in t["ents"]:
        table += struct.pack(">8I", len(e["blob"]), off + len(body), e["id"], e["rev"], *e["custom"])
        body += e["blob"]
    total = off + len(body)
    hdr = struct.pack(">8I", 0xd7b7ab1e, total, t["hs"], t["es"], cnt, t["eo"], t["pg"], t["ver"])
    return hdr + table + body

def replace_entry(stock_payload, idx, new_blob):
    t = parse(stock_payload)
    t["ents"][idx]["blob"] = new_blob
    return build(t)

def payload_size(img):
    return struct.unpack(">II", img[:8])[1]
