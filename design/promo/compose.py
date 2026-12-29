#!/usr/bin/env python3
"""把 scene.swift 渲染的帧放进图标轮廓，加上光晕、边缘光和标题层，编码成 4K 60fps 的 HEVC。

  compose.py video <帧目录> <标题.png> <输出.mp4>
  compose.py still <帧目录> <标题.png> <输出目录> <帧号...>

light.npz 是从 App Store 官方宣传片的末帧拟合出来的：图标轮廓、色调曲线、图标表面的光、外面的光晕。
下面的「参考像素」指官方竖版片子 1080×1920 的坐标，输出是它的 1.5 倍。
"""
import os
import subprocess
import sys
from multiprocessing.pool import ThreadPool

import numpy as np
from PIL import Image
from scipy.interpolate import BSpline
from scipy.ndimage import gaussian_filter, map_coordinates

W, H, K, FPS, FRAMES = 3840, 2160, 1.5, 60, 360
SCENE = 867                                       # 场景帧的边长，和 make.sh 里一致
OX, OY = 540 - W / 2 / K, 1098 - H / 2 / K        # 参考坐标 = 输出坐标 / K + 偏移

data = np.load(os.path.join(os.path.dirname(os.path.abspath(__file__)), "light.npz"))
CX, CY = data["center"]
HALF = 288.9                                      # 图标的半边长，参考像素
THETA = np.linspace(0, 2 * np.pi, 1441)
OUTLINE = np.append(data["outline"], data["outline"][0]).astype(float)


# ---- 拟合用的基函数（和 light.npz 的系数对应，不要单独改） ----------------------------

def inside(x, y):
    """到图标轮廓的距离，里面为正，参考像素。"""
    r, th = np.hypot(x, y), np.arctan2(y, x) % (2 * np.pi)
    edge = np.interp(th, THETA, OUTLINE)
    slope = (np.interp((th + 1e-3) % (2 * np.pi), THETA, OUTLINE) - np.interp((th - 1e-3) % (2 * np.pi), THETA, OUTLINE)) / 2e-3
    return (edge - r) / np.sqrt(1 + (slope / edge) ** 2)


NB = 18


def spline(u):
    knots = np.concatenate([np.full(3, -1.02), np.linspace(-1.02, 1.02, NB - 2), np.full(3, 1.02)])
    return BSpline.design_matrix(np.clip(u, -1.02, 1.02).ravel(), knots, 3).toarray()


def edge_basis(u, v, d):
    th, d = np.arctan2(v, u), np.maximum(d, 0)
    around = [np.ones_like(u)] + [f(k * th) for k in range(1, 6) for f in (np.cos, np.sin)]
    return np.stack([np.exp(-d / q) * a for q in (3.0, 9.0, 24.0) for a in around], -1)


SIGMAS = (12, 28, 60, 110, 170, 250, 360)


def halo_basis(scale, w, h, cx, cy):
    pad = int(700 / scale)
    y, x = np.mgrid[-pad:h + pad, -pad:w + pad].astype(np.float32)
    x, y = (x - cx) * scale, (y - cy) * scale
    m, u, v = np.clip(inside(x, y) / scale + 0.5, 0, 1), x / HALF, y / HALF
    return np.stack([gaussian_filter((m * p).astype(np.float32), s / scale, truncate=4)[pad:-pad, pad:-pad]
                     for s in SIGMAS for p in (1, u, v, u * v, u * u - v * v)], -1)


# ---- 预计算 -------------------------------------------------------------------------

xs, ys = (np.arange(W) + 0.5) / K - 0.5 + OX, (np.arange(H) + 0.5) / K - 0.5 + OY
X0, X1 = int((CX - HALF - 3 - OX) * K), int((CX + HALF + 4 - OX) * K)
Y0, Y1 = int((CY - HALF - 3 - OY) * K), int((CY + HALF + 4 - OY) * K)
gx, gy = (xs[X0:X1] - CX) / HALF, (ys[Y0:Y1] - CY) / HALF
XX, YY = np.meshgrid(gx, gy)
depth = inside(XX * HALF, YY * HALF)
MASK = np.clip(depth * K + 0.5, 0, 1)[..., None].astype(np.float32)

# 图标表面的光：out = GAIN * 场景 + LIFT + RIM
bx, by, edge = spline(gx), spline(gy), edge_basis(XX, YY, depth).astype(np.float32)
coef, n2, ne = data["interior"], NB * NB, edge.shape[-1]
field = lambda c: by @ c.reshape(NB, NB) @ bx.T
part = lambda j: coef[n2 + j * (n2 + ne):][:n2 + ne]
GAIN = field(coef[:n2])[..., None].astype(np.float32)
LIFT = np.stack([field(part(j)[:n2]) for j in range(3)], -1).astype(np.float32)
RIM = np.stack([edge @ part(j)[n2:] for j in range(3)], -1).astype(np.float32)

fit_scale, fit_x, fit_y = data["fit"]
k = SCENE / (2 * HALF * fit_scale)
SAMPLE = [(YY * HALF - fit_y) * k + SCENE / 2 - 0.5, (XX * HALF - fit_x) * k + SCENE / 2 - 0.5]
TONE = data["tone"]

Q = 8                                             # 光晕在 1/8 分辨率上算，四周各多留 2 格给插值
HALO = halo_basis(Q / K, W // Q + 4, H // Q + 4, (CX - OX + 0.5) * K / Q + 1.5, (CY - OY + 0.5) * K / Q + 1.5).astype(np.float32)
HALO_END = data["halo"]
rng = np.random.default_rng(7)
DITHER = ((rng.random((H, W, 1)) + rng.random((H, W, 1)) - 1) * 0.75 / 1023).astype(np.float32)   # 防色带

PAD = 130                                         # 边缘光照到轮廓外面多远，输出像素
ex = (np.arange(X0 - PAD, X1 + PAD) + 0.5) / K - 0.5 + OX - CX
ey = (np.arange(Y0 - PAD, Y1 + PAD) + 0.5) / K - 0.5 + OY - CY
EX, EY = np.meshgrid(ex, ey)
dist = inside(EX, EY).astype(np.float32)
LINE = np.exp(-(dist / 0.95) ** 2)
BEVEL = np.where(dist > 0, np.exp(-np.abs(dist) / 5), 0)
SPILL = np.exp(-np.abs(dist) / 38) * np.clip((PAD / K - np.abs(np.minimum(dist, 0))) / 30, 0, 1)
DIR = np.arctan2(EY, EX)


# ---- 时间轴（主光的走法要和 scene.swift 的 setFrame 一致） ------------------------------

def ease(a, b, t):
    u = np.clip((t - a) / (b - a), 0, 1)
    return u ** 3 * (u * (6 * u - 15) + 10)


def ease_out(a, b, t, p):
    return 1 - (1 - np.clip((t - a) / (b - a), 0, 1)) ** p


def light_angle(t):
    return -0.15 + (np.arctan2(-0.78, -0.60) + 0.15) * (0.5 * ease(0, 4.0, t) + 0.5 * ease_out(0, 4.2, t, 2.2))


def edge_light(t):
    """图标边缘像一圈玻璃倒角，只有朝着主光的那一段会亮。"""
    on = ease(0.05, 1.0, t) * (1 - ease(2.6, 4.4, t))
    if on <= 0:
        return None
    lobe = np.clip(np.cos(DIR - light_angle(t)), 0, 1) ** 2.2
    return (LINE * 0.50 + BEVEL * 0.07 + SPILL * 0.035) * lobe * on + LINE * 0.035 * on


def compose(i, frames, last, title):
    t = i / FPS
    raw = np.fromfile(f"{frames}/{min(i, last):03d}.rgb", "<u2").reshape(SCENE, SCENE, 3).astype(np.float32) / 257
    scene = np.stack([np.interp(map_coordinates(raw[..., j], SAMPLE, order=3, mode="nearest"),
                                np.linspace(0, 255, TONE.shape[1]), TONE[j]) for j in range(3)], -1) / 255
    settle = ease(1.5, 4.5, t)
    tile = (GAIN * settle + 1 - settle) * scene + LIFT * settle
    tile += RIM * (0.12 + 0.88 * ease(0.9, 4.2, t)) * ease(0.6, 4.4, t)
    tile = np.maximum(tile, 0) + (1 - ease(0.3, 1.6, t)) * 0.012

    # 光晕：先偏向主光那一侧、略暖，最后落到官方片子的样子
    level = 0.06 * ease(0, 0.4, t) + 0.40 * ease(0.3, 2.4, t) + 0.54 * ease(1.6, 4.4, t)
    side = np.zeros_like(HALO_END)
    lean, a = 0.30 * ease(0.5, 1.3, t) * (1 - ease(2.4, 4.0, t)), light_angle(t)
    for s, w in ((3, 0.55), (4, 0.35)):
        for o, c in ((1, np.cos(a)), (2, np.sin(a))):
            side[s * 5 + o] += w * c * lean * np.array([1.0, 0.90, 0.78]) * 0.42
    warm = 1 - ease(1.0, 3.4, t)
    glow = HALO @ (HALO_END * level).astype(np.float32) * np.array([1 + 0.03 * warm, 1, 1 - 0.06 * warm], np.float32)
    glow = (glow + HALO @ side.astype(np.float32)).astype(np.float32)
    box = (2, 2, 2 + W / Q, 2 + H / Q)
    img = np.stack([np.asarray(Image.fromarray(glow[..., j]).resize((W, H), Image.BICUBIC, box=box)) for j in range(3)], -1)
    img = np.maximum(img, 0) + 10 / 255

    img[Y0:Y1, X0:X1] = img[Y0:Y1, X0:X1] * (1 - MASK) + tile * MASK
    light = edge_light(t)
    if light is not None:
        area = (slice(Y0 - PAD, Y1 + PAD), slice(X0 - PAD, X1 + PAD))
        add = np.clip(light[..., None] * np.array([1.0, 0.93, 0.84], np.float32), 0, 1)
        img[area] = 1 - (1 - np.clip(img[area], 0, 1)) * (1 - add)
    img = img * (1 - title[..., 3:]) + title[..., :3] * title[..., 3:] + DITHER
    return np.clip(img * 65535 + 0.5, 0, 65535).astype("<u2")


def encoder(out):
    return subprocess.Popen([
        os.environ.get("FFMPEG", "ffmpeg"), "-v", "error", "-y",
        "-f", "rawvideo", "-pix_fmt", "rgb48le", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
        "-vf", "scale=out_color_matrix=bt709:out_range=tv:flags=accurate_rnd+full_chroma_int,format=yuv420p10le",
        "-c:v", "libx265", "-preset", "medium", "-crf", "13", "-tag:v", "hvc1",
        "-x265-params", "log-level=error:colorprim=bt709:transfer=bt709:colormatrix=bt709:range=limited:keyint=60:aq-mode=3",
        "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv",
        "-movflags", "+faststart", out], stdin=subprocess.PIPE)


def main():
    mode, frames, title_png, out, *picked = sys.argv[1:]
    title = np.asarray(Image.open(title_png).convert("RGBA")).astype(np.float32) / 255
    last = max(int(f[:3]) for f in os.listdir(frames) if f.endswith(".rgb"))
    render = lambda i: compose(i, frames, last, title)
    with ThreadPool(8) as pool:
        if mode == "still":
            os.makedirs(out, exist_ok=True)
            for i in map(int, picked):
                Image.fromarray((render(i) / 257).round().astype("uint8")).save(f"{out}/{i:03d}.png")
            return 0
        ff = encoder(out)
        for img in pool.imap(render, range(last + 1)):
            still = img.tobytes()
            ff.stdin.write(still)
        for _ in range(last + 1, FRAMES):         # 之后画面不动，重复最后一帧
            ff.stdin.write(still)
        ff.stdin.close()
        return ff.wait()


if __name__ == "__main__":
    sys.exit(main())
