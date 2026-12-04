"""等距出图管线：跟 scripts/sumeru/toolkit/isokit 同一套投影和规则，在导出时把运行时对物体的要求做掉。

运行时只看方块排遮挡（isokit/Occlusion.lua），所以图必须装在自己方块投到画布上的六边形里——
fit_scale 在导出时等比缩图、必要时挪一点，像素不动、只改画框。项目的导出脚本调这里，别再自己抄投影公式。

坐标和运行时一致：y 朝上，x、z 越大离镜头越近。注意方块的写法跟 Lua 不同：这里是 (x0, x1, y0, y1, z0, z1)。
画框 art = {"path", "origin": [x, y], "size": [w, h] 像素, "ppm": 每单位像素, "lods": [{"pixelsPerMeter": …}, …]}，
origin 相对锚点（方块底面中心的投影），单位是画布单位。

用法：sys.path.insert(0, ROOT / "dev/sumeru/isokit"); import isokit
"""
import math

import numpy as np

# 画布 = (A·(x − z), B·(x + z) − H·y)。默认米制（拾荒日记）；像素画布启动时 set_proj(64, 32, 80)。
A, B, H = math.sqrt(0.5), math.sqrt(0.5) / 2, math.sqrt(3) / 2


def set_proj(a, b, h):
    global A, B, H
    A, B, H = a, b, h


def project(p):
    x, y, z = p
    return A * (x - z), B * (x + z) - H * y


def ground(sx, sy, y=0.0):
    """画布点 → 高度 y 那层水平面上的 (x, z)。"""
    d, s = sx / A, (sy + H * y) / B
    return (s + d) / 2, (s - d) / 2


def box_hex(b):
    """方块投成的六边形沿三条轴的范围：u = x − z，p = 2B·x − H·y，q = 2B·z − H·y。返回 (下限[3], 上限[3])。"""
    x0, x1, y0, y1, z0, z1 = b
    b2 = 2 * B
    return (np.array([x0 - z1, b2 * x0 - H * y1, b2 * z0 - H * y1]),
            np.array([x1 - z0, b2 * x1 - H * y0, b2 * z1 - H * y0]))


def canvas_axes(X, Y):
    """画布点在六边形三轴上的坐标（跟 box_hex 同一套）。"""
    r = B / A
    return X / A, r * X + Y, Y - r * X


def anchor(boxes):
    """锚点：占地中心、贴底 (x, y, z)。"""
    return ((min(b[0] for b in boxes) + max(b[1] for b in boxes)) / 2, min(b[2] for b in boxes),
            (min(b[4] for b in boxes) + max(b[5] for b in boxes)) / 2)


def turn_boxes(boxes, turn):
    """朝向 0–3，跟 isokit/Orient.lua 一样：bit1 绕中心转 180°，bit0 x/z 对调。"""
    out = []
    for x0, x1, y0, y1, z0, z1 in boxes:
        if turn & 2:
            x0, x1, z0, z1 = -x1, -x0, -z1, -z0
        if turn & 1:
            x0, x1, z0, z1 = z0, z1, x0, x1
        out.append((x0, x1, y0, y1, z0, z1))
    return out


FIT_STEP = 0.0025
FIT_SLACK = 0.001   # 毛边：千分之一的不透明像素落在外面不管
FIT_SHIFT = 0.05    # 图最多挪这么多（画布单位）：画的东西本来就没对正方块的，挪正了能少缩
FIT_MIN = 0.5


def fit_scale(alpha, art, boxes, start=1.0, *, label="", step=FIT_STEP, slack=FIT_SLACK, max_shift=FIT_SHIFT,
              min_scale=FIT_MIN):
    """图要缩到多少、挪多少，才能整张装进方块投到画布上的六边形。
    alpha：图的不透明掩码（二维布尔，整张图，跟 art["size"] 同比例）。只缩不裁：支点是锚点（脚不离地）；
    只有一个方块时再允许挪一点，挪多了宁可多缩。返回 (缩放, 挪 x, 挪 y, 支点 x, 支点 y)，缩到 min_scale 以下报错。"""
    rows, cols = np.nonzero(alpha)
    px, py = project(anchor(boxes))
    if not len(rows):
        return 1.0, 0.0, 0.0, px, py
    ppm, (ox, oy) = art["ppm"], art["origin"]
    height, width = alpha.shape
    X = ox + (cols + 0.5) / width * art["size"][0] / ppm
    Y = oy + (rows + 0.5) / height * art["size"][1] / ppm
    r = B / A
    bounds = [box_hex(b) for b in boxes]

    def axes(s, tx, ty):
        return canvas_axes(px + s * (X - px) + tx, py + s * (Y - py) + ty)

    def outside(s, tx=0.0, ty=0.0):
        a = axes(s, tx, ty)
        ok = np.zeros(len(X), bool)
        for lo, hi in bounds:
            ok |= np.logical_and.reduce([(a[k] >= lo[k] - 1e-9) & (a[k] <= hi[k] + 1e-9) for k in range(3)])
        return (~ok).sum()

    def shift(s):
        """单个方块：挪 (tx, ty) 让 p 移 u = r·tx + ty、q 移 v = ty − r·tx、u 轴移 (u − v)/2B；
        u、v 各在一段里、u − v 也在一段里，挑离不挪最近的那个。"""
        (lo, hi), = bounds
        q = [np.quantile(a, [slack / 6, 1 - slack / 6]) for a in axes(s, 0.0, 0.0)]
        U, V = (lo[1] - q[1][0], hi[1] - q[1][1]), (lo[2] - q[2][0], hi[2] - q[2][1])
        D = (2 * B * (lo[0] - q[0][0]), 2 * B * (hi[0] - q[0][1]))
        if U[0] > U[1] or V[0] > V[1] or max(U[0] - V[1], D[0]) > min(U[1] - V[0], D[1]):
            return None
        u, v = np.meshgrid(np.append(np.linspace(*U, 81), np.clip(0, *U)), np.append(np.linspace(*V, 81), np.clip(0, *V)))
        u, v = u.ravel(), v.ravel()
        ok = (u - v >= D[0] - 1e-9) & (u - v <= D[1] + 1e-9)
        if not ok.any():
            return None
        tx, ty = ((u - v) / (2 * r))[ok], ((u + v) / 2)[ok]
        i = np.argmin(tx * tx + ty * ty)
        return float(tx[i]), float(ty[i])

    limit, s = slack * len(X), round(start, 4)
    while True:
        if outside(s) <= limit:
            return s, 0.0, 0.0, px, py
        t = shift(s) if len(bounds) == 1 else None
        if t and math.hypot(*t) <= max_shift and outside(s, *t) <= limit:
            return s, t[0], t[1], px, py
        s = round(s - step, 4)
        if s < min_scale:
            raise ValueError(f"{label}: 图要缩到 {min_scale} 以下才装得进方块，先查方块尺寸")


def apply_fit(art, fit):
    """把 fit_scale 的结果写进画框：origin 绕支点缩再挪，ppm 和各档 lods 除以缩放，记下 "fit"。不用缩时原样返回。"""
    s, tx, ty, px, py = fit
    if s >= 1 and not (tx or ty):
        return art
    ox, oy = art["origin"]
    return {**art, "origin": [round(px + s * (ox - px) + tx, 6), round(py + s * (oy - py) + ty, 6)],
            "ppm": round(art["ppm"] / s, 4),
            "lods": [{**l, "pixelsPerMeter": round(l["pixelsPerMeter"] / s, 4)} for l in art["lods"]],
            "fit": [s, round(tx, 6), round(ty, 6)]}
