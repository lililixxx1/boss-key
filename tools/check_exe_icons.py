"""Verify that a compiled BossKey.exe really embeds the two tray icons as RT_GROUP_ICON 101 / 102.

    python check_exe_icons.py <BossKey.exe> <idle.ico> <hidden.ico>

Walks the PE resource directory by hand (no third-party modules), then compares every
image payload inside each icon group with the payloads of the corresponding .ico file.
"""
import hashlib
import struct
import sys

exe, ico_idle, ico_hidden = sys.argv[1:4]


def load(path):
    d = open(path, "rb").read()
    e_lfanew = struct.unpack_from("<I", d, 0x3C)[0]
    assert d[e_lfanew:e_lfanew + 4] == b"PE\0\0", "not a PE file"
    coff = e_lfanew + 4
    nsec = struct.unpack_from("<H", d, coff + 2)[0]
    optsize = struct.unpack_from("<H", d, coff + 16)[0]
    opt = coff + 20
    magic = struct.unpack_from("<H", d, opt)[0]
    dd = opt + (112 if magic == 0x20B else 96)
    res_rva, res_size = struct.unpack_from("<II", d, dd + 2 * 8)
    assert res_rva, "no resource directory"
    sect = opt + optsize
    sections = []
    for i in range(nsec):
        o = sect + i * 40
        vsize, va, rawsize, rawptr = struct.unpack_from("<IIII", d, o + 8)
        sections.append((va, max(vsize, rawsize), rawptr))

    def rva2off(rva):
        for va, size, rawptr in sections:
            if va <= rva < va + size:
                return rva - va + rawptr
        raise ValueError("rva not mapped: %x" % rva)

    base = rva2off(res_rva)

    def walk(off, path):
        _, _, _, _, nname, nid = struct.unpack_from("<IIHHHH", d, off)
        out = []
        e = off + 16
        for i in range(nname + nid):
            name, ofs = struct.unpack_from("<II", d, e + i * 8)
            if name & 0x80000000:                       # named entry: offset -> WORD length + UTF-16 chars
                ln = struct.unpack_from("<H", d, base + (name & 0x7FFFFFFF))[0]
                key = d[base + (name & 0x7FFFFFFF) + 2: base + (name & 0x7FFFFFFF) + 2 + ln * 2].decode("utf-16-le")
            else:
                key = str(name)
            if ofs & 0x80000000:                        # sub-directory
                out += walk(base + (ofs & 0x7FFFFFFF), path + [key])
            else:                                       # leaf: IMAGE_RESOURCE_DATA_ENTRY, RVA / Size / CodePage / Reserved
                rva, size, _, _ = struct.unpack_from("<IIII", d, base + ofs)
                out.append((path + [key], rva2off(rva), size))
        return out

    return d, walk(base, [])


def ico_payloads(path):
    d = open(path, "rb").read()
    _, typ, cnt = struct.unpack_from("<HHH", d, 0)
    assert typ == 1
    out = []
    for i in range(cnt):
        w, h, cc, _, planes, bpp, size, off = struct.unpack_from("<BBBBHHII", d, 6 + i * 16)
        out.append(((w or 256), (h or 256), bpp, size, hashlib.sha256(d[off:off + size]).hexdigest()))
    return out


d, res = load(exe)
# 三级目录：类型 / 名称或 ID / 语言；名称在第二级
groups = {int(p[1]): (off, size) for p, off, size in res if p[0] == "14"}
icons = {int(p[1]): (off, size) for p, off, size in res if p[0] == "3"}
print("resource types:", sorted({p[0] for p, _, _ in res}, key=int))
print("RT_GROUP_ICON ids:", sorted(groups), " langs:", sorted({p[2] for p, _, _ in res if p[0] == "14"}))
print("RT_ICON ids     :", sorted(icons))
fails = 0
for gid, ico in ((101, ico_idle), (102, ico_hidden)):
    if gid not in groups:
        print("FAIL group %d missing" % gid)
        fails += 1
        continue
    off, size = groups[gid]
    _, typ, cnt = struct.unpack_from("<HHH", d, off)
    got = []
    for i in range(cnt):
        w, h, cc, _, planes, bpp, nbytes, iid = struct.unpack_from("<BBBBHHIH", d, off + 6 + i * 14)
        ioff, isize = icons[iid]
        got.append(((w or 256), (h or 256), bpp, nbytes, hashlib.sha256(d[ioff:ioff + isize]).hexdigest()))
    want = ico_payloads(ico)
    same = sorted(got) == sorted(want)
    fails += not same
    print("%s group %d == %s  (%d images: %s)" % ("PASS" if same else "FAIL", gid, ico.split("\\")[-1], cnt,
                                                   ", ".join("%dx%d@%d" % (w, h, b) for w, h, b, _, _ in sorted(got))))
    if not same:
        print("   exe :", got)
        print("   ico :", want)
print("version info strings present:", [s for s in ("BossKey",) if s.encode("utf-16-le") in d])
print("CHECK: %d failed" % fails)
sys.exit(1 if fails else 0)
