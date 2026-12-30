#!/usr/bin/env python3
"""给立绘生成会动的数据 app/web/live/<角色>/<姿态>.js（播放在 app/web/live-warp.js）。目前只有 Claude 原版和驯鹿暖冬的对位数据。
  量：live_warp.py <角色> <姿态> --out 图.png              脸放大三倍、带坐标格，读出两只眼睛外眼角（睫毛尖）的坐标
  做：live_warp.py <角色> <姿态> 左x,左y 右x,右y [左 右] --out 图.png   写数据，再出一张睁眼 / 闭眼对照图
左右按画面算。眼睛的状态：2 睁着、会眨（默认），1 只动眼神（被东西挡住），0 本来就闭着
"""
import argparse, base64, cmath, io, json, re
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage, optimize

ROOT = Path(__file__).resolve().parent.parent
# 每套脸拿哪张图当基准，和那张上量出来的外眼角、眼睛位置、下巴。别的图先按外眼角缩放、旋转、平移过去，再让每只睁着的眼睛自己对齐
BASE = {
    "claude": ("idle-2", (150 + 240j, 368 + 217j), (195.2 + 250j, 321.8 + 235j), 257 + 314.7j),
    "claude-antlers": ("idle", (150 + 222j, 337 + 200j), (193 + 232j, 300 + 221j), 245 + 283j),
}

ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("char"); ap.add_argument("pose"); ap.add_argument("tips", nargs="*"); ap.add_argument("--out", required=True)
a = ap.parse_args()
REF, TIPS, EYES, CHIN = BASE[a.char]
src = ROOT / "characters" / a.char / f"{a.pose}.webp"
art = Image.open(src).convert("RGBA")

if not a.tips:
    x0, y0, w, h = max(0, art.width // 2 - 170), 120, 340, 190
    im = Image.new("RGBA", (w * 3, h * 3), (200, 215, 230, 255))
    im.alpha_composite(art.crop((x0, y0, x0 + w, y0 + h)).resize(im.size))
    d = ImageDraw.Draw(im)
    for x in range(-x0 % 20, w, 20):
        d.line((x * 3, 0, x * 3, h * 3), fill=(90, 90, 255)); d.text((x * 3 + 2, 2), str(x0 + x), fill="blue")
    for y in range(0, h, 20):
        d.line((0, y * 3, w * 3, y * 3), fill=(90, 90, 255)); d.text((2, y * 3 + 2), str(y0 + y), fill="blue")
    im.save(a.out)
    raise SystemExit(a.out)

left, right = (complex(*map(float, t.split(","))) for t in a.tips[:2])
state = [int(n) for n in a.tips[2:4]] or [2, 2]
k = (right - left) / (TIPS[1] - TIPS[0])
at = lambda z: left + (z - TIPS[0]) * k
s, tilt = abs(k), cmath.phase(k)
xy = lambda z: [round(z.real, 1), round(z.imag, 1)]

U, V = np.meshgrid(np.arange(-52, 53, 2), np.arange(-34, 35, 2))
grid = U + 1j * V
def tone(im):
    bg = Image.new("RGBA", im.size, "white"); bg.alpha_composite(im)
    return ndimage.gaussian_filter(np.asarray(bg.convert("RGB"), float), (1.5, 1.5, 0))
def sample(px, z):
    return np.stack([ndimage.map_coordinates(px[..., c], [z.imag, z.real], order=1, mode="nearest") for c in range(3)])
idle, here = tone(Image.open(ROOT / "characters" / a.char / f"{REF}.webp").convert("RGBA")), tone(art)
def fit(e, scale=None):
    """挪一挪、转一转（scale 不给就连大小一起），让这只眼睛和基准图的最像。返回 位置、倾斜、大小"""
    want, z = sample(idle, e + grid), at(e)
    size = lambda p: scale or s * (1 + p[3] / 50)
    place = lambda p: (z + complex(p[0], p[1]), tilt + p[2] / 50, size(p))
    def miss(p):
        c, r, n = place(p)
        return np.abs(sample(here, c + grid * n * cmath.exp(1j * r)) - want).mean() + .05 * (p[0] ** 2 + p[1] ** 2 + p[2] ** 2 + p[3] ** 2)
    return place(min((optimize.minimize(miss, (dx, dy, 0, 0), method="Powell", options={"maxiter": 12}) for dx in (0, 7) for dy in (-3, 3)), key=lambda o: o.fun).x)
seen = [e for e, n in zip(EYES, state) if n == 2]
if seen:
    s = max(s, float(sum(fit(e)[2] for e in seen) / len(seen)))   # 两只眼睛共用一个大小；不缩小，免得睫毛尖盖不住
placed = [fit(e, s)[:2] if n == 2 else (at(e), tilt) for e, n in zip(EYES, state)]
eyes = [[*xy(z), round(float(r), 3), n] for (z, r), n in zip(placed, state)]
data = {"chin": xy(at(CHIN)), "s": round(s, 3), "eyes": eyes, "src": "data:image/webp;base64," + base64.b64encode(src.read_bytes()).decode()}
live = ROOT / "app" / "web" / "live" / a.char
(live / f"{a.pose}.js").write_text(f"// 由 {src.relative_to(ROOT)} 生成\nLiveWarp.data({json.dumps(data, separators=(',', ':'))})\n", encoding="utf-8")

# 闭眼图照 live-warp.js 的办法贴上去，看盖没盖住睁着的眼睛
lids = json.loads(re.search(r"LiveWarp\.data\((.*)\)", (live / "lids.js").read_text(encoding="utf-8"), re.S)[1])
lid = Image.open(io.BytesIO(base64.b64decode(lids["src"].split(",")[1]))).convert("RGBA")
shut = art.copy()
for (ex, ey, lean, n), (lx, ly) in zip(eyes, lids["at"]):
    if n < 2:
        continue
    r = cmath.exp(-1j * lean) / s
    off = complex(lx, ly) - complex(ex, ey) * r
    patch = lid.transform(art.size, Image.AFFINE, (r.real, -r.imag, off.real, r.imag, r.real, off.imag), Image.BICUBIC)
    keep = Image.new("L", art.size)
    ImageDraw.Draw(keep).polygon([(p.real, p.imag) for p in (complex(ex, ey) + complex(u, v) / r for u, v in ((-60, -50), (60, -50), (60, 50), (-60, 50)))], fill=255)
    shut.alpha_composite(Image.composite(patch, Image.new("RGBA", art.size), keep))
im = Image.new("RGBA", (art.width * 2, art.height), (200, 215, 230, 255))
im.alpha_composite(art); im.alpha_composite(shut, (art.width, 0))
im.save(a.out)
print(f"{a.char}/{a.pose}.js", {k: v for k, v in data.items() if k != "src"}, a.out)
