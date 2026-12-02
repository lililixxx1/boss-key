#!/usr/bin/env python3
"""生成 BossKey 的两枚托盘图标（纯标准库，无第三方依赖）。

    python tools/make_icons.py               生成当前选定的那套到 ../icons/
    python tools/make_icons.py keycap        生成指定的候选（名字见 --list）
    python tools/make_icons.py --list        列出所有候选
    python tools/make_icons.py --preview 目录   把所有候选、两种状态导出成 PNG 供挑选

输出到脚本同级的 ../icons/ 下：
    boss-key.ico         空闲态
    boss-key-hidden.ico  隐藏中态

图形用归一化坐标 [0,1] 上的有符号距离场（SDF）描述，按像素尺寸做解析抗锯齿，
所以同一套形状在 16px 和 256px 下都平滑。每枚 ico 内含 16/20/24/32/48 的 BMP
和 256 的 PNG，托盘按 DPI 自动选最接近的一档。想加新图案：在下面写两个
draw(x, y) -> RGBA 的函数（空闲 / 隐藏中），登记进 SHAPES 即可。
"""

import math
import os
import struct
import sys
import zlib

SMALL_SIZES = (16, 20, 24, 32, 48)
PNG_SIZE = 256

# ---- 调色板 ----
DARK = (0x1C, 0x27, 0x33)
WHITE = (0xFF, 0xFF, 0xFF)
KEY_TOP = (0xF4, 0xF6, 0xF8)      # 键帽顶面（凸起）
KEY_DOWN = (0x2B, 0x37, 0x46)     # 键帽顶面（按下）
EDGE_LIGHT = (0xDF, 0xE6, 0xEC)
BLUE = (0x25, 0x63, 0xEB)
BLUE_TOP = (0x3B, 0x82, 0xF6)
BLUE_BOT = (0x1D, 0x4E, 0xD8)
AMBER = (0xF2, 0x86, 0x0A)
AMBER_TOP = (0xFF, 0xBE, 0x33)
AMBER_BOT = (0xF0, 0x7A, 0x05)
GLASS = (0xD6, 0xE7, 0xF2)


# ---- SDF 原语 ----
def clamp01(v):
    return 0.0 if v < 0.0 else 1.0 if v > 1.0 else v


def sd_circle(x, y, cx, cy, r):
    return math.hypot(x - cx, y - cy) - r


def sd_seg(px, py, ax, ay, bx, by):
    pax, pay, bax, bay = px - ax, py - ay, bx - ax, by - ay
    h = clamp01((pax * bax + pay * bay) / (bax * bax + bay * bay))
    return math.hypot(pax - bax * h, pay - bay * h)


def sd_round_box(x, y, cx, cy, hw, hh, r):
    qx = abs(x - cx) - hw + r
    qy = abs(y - cy) - hh + r
    return math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - r


def sd_poly(px, py, pts):
    """凸/凹多边形均可（iq 的有符号距离公式）。"""
    d = float("inf")   # 初始上界必须足够大，否则原点附近的距离会被压低
    s = 1.0
    n = len(pts)
    for i in range(n):
        j = i - 1
        ex, ey = pts[j][0] - pts[i][0], pts[j][1] - pts[i][1]
        wx, wy = px - pts[i][0], py - pts[i][1]
        h = clamp01((wx * ex + wy * ey) / (ex * ex + ey * ey))
        bx, by = wx - ex * h, wy - ey * h
        d = min(d, bx * bx + by * by)
        c1, c2, c3 = py >= pts[i][1], py < pts[j][1], ex * wy > ey * wx
        if (c1 and c2 and c3) or (not c1 and not c2 and not c3):
            s = -s
    return s * math.sqrt(d)


def sd_letter_b(x, y, cx, top, mid, bot, w_top, w_bot, r):
    """字母 B 的笔画中心线：左竖线 + 上小下大两个圆角"碗"，cx 是竖线的 x。"""
    stem = sd_seg(x, y, cx, top, cx, bot)
    upper = sd_round_box(x, y, cx + w_top / 2, (top + mid) / 2, w_top / 2, (mid - top) / 2, r)
    lower = sd_round_box(x, y, cx + w_bot / 2, (mid + bot) / 2, w_bot / 2, (bot - mid) / 2, r)
    return min(stem, upper, lower)


px_size = [PNG_SIZE]   # 当前渲染的像素边长


def stroke(sdf, half_w):
    """把任意 SDF 变成宽 2*half_w 的描边；细线在小尺寸下保证不少于约 1.2px。"""
    return abs(sdf) - max(half_w, 0.6 / px_size[0])


def pen(sdf_fn, half_w):
    """stroke 的函数版。"""
    return lambda x, y: stroke(sdf_fn(x, y), half_w)


# ---- 颜色与合成 ----
def solid(rgb, alpha=1.0):
    return lambda x, y: rgb + (alpha,)


def vgrad(top, bottom, y0, y1):
    """从 y0 到 y1 的竖向渐变。"""
    def color(x, y):
        t = clamp01((y - y0) / (y1 - y0))
        return tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)) + (1.0,)
    return color


def composite(layers, x, y):
    """按图层顺序做 over 合成，返回非预乘 RGBA（0-255）。"""
    px = 1.0 / px_size[0]
    r = g = b = a = 0.0
    for color, sdf in layers:
        cr, cg, cb, ca = color(x, y)
        cov = clamp01(0.5 - sdf(x, y) / px) * ca
        r = cr * cov + r * (1.0 - cov)
        g = cg * cov + g * (1.0 - cov)
        b = cb * cov + b * (1.0 - cov)
        a = cov + a * (1.0 - cov)
    if a <= 0.0:
        return (0, 0, 0, 0)
    return (int(round(r)), int(round(g)), int(round(b)), int(round(a * 255)))


# ---- 候选图案：每个是 (显示名, 空闲 draw, 隐藏中 draw) ----
def keycap(pressed):
    """键帽：凸起的浅色键帽 + 蓝色 B；隐藏中 = 键帽被按下，B 变琥珀色。"""
    def draw(x, y):
        cy = 0.515 if pressed else 0.465
        base = lambda x, y: sd_round_box(x, y, 0.5, 0.525, 0.37, 0.355, 0.10)      # 底座（侧壁）
        face = lambda x, y: sd_round_box(x, y, 0.5, cy, 0.37, 0.345, 0.10)         # 顶面
        glyph = pen(lambda x, y: sd_letter_b(x, y, 0.383, 0.28, 0.455, 0.68, 0.19, 0.235, 0.045), 0.046)
        if pressed:
            layers = [
                (solid(DARK), base),
                (solid(KEY_DOWN), face),
                (solid(EDGE_LIGHT), pen(face, 0.018)),
                (solid(AMBER), glyph),
            ]
        else:
            layers = [
                (solid(DARK), base),
                (solid(KEY_TOP), face),
                (solid(DARK), pen(face, 0.02)),       # 顶面一圈深色轮廓：浅色任务栏上也分得清
                (solid(BLUE), glyph),
            ]
        return composite(layers, x, y)
    return draw


def badge(hidden):
    """圆形徽标 + 白色粗 B；隐藏中 = 橙色 + 深色外环。"""
    def draw(x, y):
        disc = lambda x, y: sd_circle(x, y, 0.5, 0.5, 0.41)
        glyph = pen(lambda x, y: sd_letter_b(x, y, 0.3825, 0.28, 0.465, 0.70, 0.19, 0.235, 0.045), 0.05)
        if hidden:
            layers = [
                (solid(DARK), lambda x, y: sd_circle(x, y, 0.5, 0.5, 0.42)),
                (vgrad(AMBER_TOP, AMBER_BOT, 0.06, 0.94), lambda x, y: sd_circle(x, y, 0.5, 0.5, 0.375)),
                (solid(WHITE), glyph),
            ]
        else:
            layers = [
                (vgrad(BLUE_TOP, BLUE_BOT, 0.09, 0.91), disc),
                (solid(WHITE), glyph),
            ]
        return composite(layers, x, y)
    return draw


def blind(closed):
    """卷帘：窗框 + 卷起的帘轴；隐藏中 = 帘子放下（橙色百叶）。"""
    def draw(x, y):
        frame = lambda x, y: sd_round_box(x, y, 0.5, 0.5, 0.36, 0.38, 0.08)
        roller = lambda x, y: sd_round_box(x, y, 0.5, 0.225, 0.315, 0.07, 0.035)
        slats = lambda x, y: min(sd_round_box(x, y, 0.5, yc, 0.31, 0.06, 0.02) for yc in (0.37, 0.555, 0.74))
        shine = lambda x, y: min(sd_round_box(x, y, 0.5, yc, 0.24, 0.017, 0.017) for yc in (0.52, 0.65))
        layers = [
            (solid(GLASS), lambda x, y: frame(x, y) + 0.03),
            (solid(DARK), pen(frame, 0.03)),
        ]
        if closed:
            layers += [
                (solid(DARK), roller),
                (vgrad(AMBER_TOP, AMBER_BOT, 0.28, 0.82), slats),
            ]
        else:
            layers += [
                (solid(BLUE), roller),
                (solid(WHITE, 0.9), shine),
            ]
        return composite(layers, x, y)
    return draw


SHIELD_PTS = [(0.5, 0.125), (0.818, 0.226), (0.818, 0.456), (0.5, 0.88), (0.182, 0.456), (0.182, 0.226)]


def shield(hidden):
    """盾牌 + 对勾；隐藏中 = 橙色实心盾。"""
    def draw(x, y):
        body = lambda x, y: sd_poly(x, y, SHIELD_PTS)
        check = pen(lambda x, y: min(sd_seg(x, y, 0.35, 0.46, 0.46, 0.57), sd_seg(x, y, 0.46, 0.57, 0.66, 0.33)), 0.04)
        if hidden:
            layers = [(vgrad(AMBER_TOP, AMBER_BOT, 0.09, 0.91), body), (solid(DARK), pen(body, 0.03)), (solid(WHITE), check)]
        else:
            layers = [(solid(WHITE), body), (solid(BLUE), pen(body, 0.045)), (solid(BLUE), check)]
        return composite(layers, x, y)
    return draw


SHAPES = {
    "keycap": ("键帽 B", keycap(False), keycap(True)),
    "badge": ("圆徽 B", badge(False), badge(True)),
    "blind": ("卷帘", blind(False), blind(True)),
    "shield": ("盾牌", shield(False), shield(True)),
}
DEFAULT = "keycap"   # 改这里即可换掉生成的那套


# ---- 渲染与文件格式 ----
def render(size, draw):
    """返回 size 行、每行 size*4 字节的 RGBA（自上而下）。"""
    px_size[0] = size
    rows = []
    for j in range(size):
        y = (j + 0.5) / size
        row = bytearray()
        for i in range(size):
            row += bytes(draw((i + 0.5) / size, y))
        rows.append(bytes(row))
    return rows


def bmp_image(rows):
    s = len(rows)
    hdr = struct.pack("<IiiHHIIiiII", 40, s, s * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    pixels = bytearray()
    mask = bytearray()
    stride = ((s + 31) // 32) * 4
    for y in reversed(range(s)):          # 图标位图自下而上
        src = rows[y]
        line = bytearray(s * 4)
        mrow = bytearray(stride)
        for x in range(s):
            r, g, b, a = src[x * 4:x * 4 + 4]
            line[x * 4:x * 4 + 4] = bytes((b, g, r, a))
            if a == 0:
                mrow[x // 8] |= 0x80 >> (x % 8)
        pixels += line
        mask += mrow
    return hdr + bytes(pixels) + bytes(mask)


def png_bytes(w, h, rows):
    raw = b"".join(b"\x00" + row for row in rows)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9))
            + chunk(b"IEND", b""))


def build_ico(draw):
    images = [(s, bmp_image(render(s, draw))) for s in SMALL_SIZES]
    images.append((PNG_SIZE, png_bytes(PNG_SIZE, PNG_SIZE, render(PNG_SIZE, draw))))
    out = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    for s, data in images:
        out += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(data), offset)
        offset += len(data)
    for _, data in images:
        out += data
    return out


def export_previews(out_dir):
    """所有候选 × 两种状态 × 16/32/256 导出 PNG，并打印每张图里实际出现了哪些调色板颜色。"""
    palette = {"深色": DARK, "白": WHITE, "键帽顶": KEY_TOP, "键帽按": KEY_DOWN, "浅边": EDGE_LIGHT,
               "蓝": BLUE, "琥珀": AMBER, "玻璃": GLASS}
    os.makedirs(out_dir, exist_ok=True)
    for name, (label, open_fn, hidden_fn) in SHAPES.items():
        for state, draw in (("open", open_fn), ("hidden", hidden_fn)):
            for s in (16, 32, 256):
                rows = render(s, draw)
                path = os.path.join(out_dir, f"{name}-{state}-{s}.png")
                with open(path, "wb") as f:
                    f.write(png_bytes(s, s, rows))
                opaque = sum(1 for row in rows for x in range(s) if row[x * 4 + 3] > 127)
                seen = []
                for cname, c in palette.items():
                    n = 0
                    for row in rows:
                        for x in range(s):
                            r, g, b, a = row[x * 4:x * 4 + 4]
                            if a > 200 and abs(r - c[0]) + abs(g - c[1]) + abs(b - c[2]) < 40:
                                n += 1
                    if n >= max(3, s * s // 400):
                        seen.append(f"{cname}×{n}")
                print(f"{name:7s} {state:7s} {s:3d}px  opaque={opaque / (s * s):.2f}  colors: {' '.join(seen)}")


def main(argv):
    if "--list" in argv:
        for name, (label, _, _) in SHAPES.items():
            print(f"{name:8s} {label}" + ("   <- 默认" if name == DEFAULT else ""))
        return 0
    if "--preview" in argv:
        i = argv.index("--preview")
        if i + 1 >= len(argv):
            print("用法：make_icons.py --preview <目录>")
            return 2
        export_previews(argv[i + 1])
        return 0
    name = argv[0] if argv else DEFAULT
    if name not in SHAPES:
        print(f"没有叫 {name!r} 的候选。可选：{'、'.join(SHAPES)}")
        return 2
    out_dir = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "icons"))
    os.makedirs(out_dir, exist_ok=True)
    for fname, draw in (("boss-key.ico", SHAPES[name][1]), ("boss-key-hidden.ico", SHAPES[name][2])):
        path = os.path.join(out_dir, fname)
        with open(path, "wb") as f:
            f.write(build_ico(draw))
        print("wrote", path, os.path.getsize(path), "bytes")
    print("当前图案：", SHAPES[name][0])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
