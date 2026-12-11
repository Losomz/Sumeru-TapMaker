# IsoKit：等距世界

`require("sumeru.toolkit.isokit")` 返回等距世界的规则：谁挡谁、东西能放哪、点到了谁、镜头怎么缩放。

物体只交**预制体**（方块 + 图）和**位置**，规则都在这里。规则改一处，所有物体一起生效，物体不写特例。

```
物体（项目给）                世界（isokit 管）
  预制体：方块、图、朝向  ─┐    Occlusion  遮挡：只看方块排前后
  位置：x z / 台面 / 墙   ─┼─→  Place      摆放：吸格、占地、台面、墙上
                           │    Arrange    自动摆：挑空位
项目给一次：               │    Sprite     图怎么贴：锚点、清晰度、点选
  投影 Proj.Set            ┘    Camera     镜头：装进屏幕、缩放、双指
  结构 Space.Build(data)
出图管线 dev/sumeru/isokit/isokit.py：在导出时做掉规则对图的要求（fit_scale）
```

纯 Lua 数学，不碰引擎、UI 和具体游戏。画图、读像素、存档由项目自己做。

## 坐标和投影

- 世界坐标：y 朝上，x、z 越大离镜头越近。
- 画布 = (a·(x − z), b·(x + z) − h·y)。屏幕 = 画布 × ppm + 偏移（Camera）。
- 项目启动时设一次，之后所有模块只读 `Proj`：

```lua
local Iso = require("sumeru.toolkit.isokit")
Iso.Proj.Set({ a = math.sqrt(0.5), b = math.sqrt(0.5) / 2, h = math.sqrt(3) / 2 }) -- 默认，米制（拾荒日记）
Iso.Proj.Set({ a = 64, b = 32, h = 80 })  -- 像素画布：地面 2:1 菱形、1 格高 80 像素
```

- 项目的 z 朝上（例如地面用 x、y）时，传进来之前换成 (x, 高, y)。
- 格子大小等手感数在 `Grid` 的字段上，启动时直接改，比如 `Iso.Grid.SIZE = 1`。

## 物体要交什么

| 字段 | 说明 |
|---|---|
| `boxes` | `IsoBox[]`，每个 `{x0, y0, z0, x1, y1, z1}`，世界单位。遮挡、摆放、碰撞只看它 |
| `rank` | 分不出前后（穿插）时的先后，小的先画 |
| `contactKind` | `"panel"` 结构面板（墙、屋顶），`"placed"` 摆放的东西，其他 nil |
| 图 `IsoArt` | `{path, origin={x,y}, size={w,h}, ppm, lods}`，origin 相对锚点（方块底面中心的投影），单位是画布单位 |

**对图只有一个要求：图必须装在自己方块的投影里。**

- 遮挡只看方块。图要是伸出方块，伸出去的那块就会被排错前后。
- 别在运行时补，导出时用管线做：`isokit.fit_scale` 会把图等比缩小，必要时挪一点（只改画框，像素不动），然后 `apply_fit` 写回画框。
- 新加的规则如果对物体有要求，也做进管线，别让每个物体自己守。

## 模块

| 模块 | 干什么 |
|---|---|
| `Proj` | 投影：`Project` 世界→画布、`Ground` 画布→地面、`OnWall` 画布→墙面、`Axes` 六边形三轴 |
| `Occlusion` | `Sort(items)` 排画的顺序；有东西在动时 `Sort(items, moving)` 多给一份 graph，之后每帧 `UpdateMoving(graph, order)` 只重算动的那几件；`Relation`、`Overlap`、`Covers`（点在不在投影里）、`Intersect`（撞没撞） |
| `Space` | `Build(data)` 用结构数据（面板、支撑面、院子、墙、视角）建出能摆东西的格子；`HitsPanel` |
| `Place` | `New(space)` 建一块板子；`Check` 只问不改，`Put`、`Move`、`Turn` 改板子；`Why(id)` 出文案，`Place.WHY` 可以整表换 |
| `Arrange` | `All(board, list, opts)` 按房间优先级自动摆，只走 `Place.Check` |
| `Orient` | 朝向 0–3（bit1 转 180°，bit0 x/z 对调），方块、尺寸、台面偏移都跟着换 |
| `Grid` | 吸格、占地格、贴边判断；手感数都在字段上 |
| `Sprite` | `Anchor` 锚点、`Rect` 画框、`Level` 挑清晰度、`HitGrid` 点选网格、`Frame`/`UV` 立牌图（贴墙、铺地、立着） |
| `Camera` | `Fit`、`Zoom`、`Pinch`、`Screen`、`Canvas`、`Ground`；cam 是带 ox、oy、ppm、fitScale 的任何表 |

## 最小用法

```lua
local Iso = require("sumeru.toolkit.isokit")

local board = Iso.Place.New(Iso.Space.Build(require("data.house_a")))
local ok, why = Iso.Place.Check(board, "sofa", def, { on = "floor", x = 1.5, z = 2, turn = 0 })
if not ok then Toast(Iso.Place.Why(why)) end

-- 每帧：把要画的东西交给 Occlusion 排序，再按顺序画
local order = Iso.Occlusion.Sort(drawables)   -- drawables: { key, boxes, rank, contactKind }
for _, d in ipairs(order) do
    local sx, sy = Iso.Camera.Screen(stage, Iso.Sprite.Anchor(d.boxes))
    DrawArt(d, sx, sy)                          -- 项目自己画
end
```

## 出图管线（Python）

`dev/sumeru/isokit/isokit.py` 用同一套投影，导出脚本 `sys.path.insert(0, ROOT / "dev/sumeru/isokit"); import isokit`。

- 投影：`set_proj(a, b, h)`、`project`、`ground`。
- 方块：`box_hex`、`anchor`、`turn_boxes`。
- 装图：`fit_scale(alpha, art, boxes)` 加 `apply_fit(art, fit)`。
- ⚠️ Python 里方块写法是 `(x0, x1, y0, y1, z0, z1)`，跟 Lua 的 `{x0, y0, z0, x1, y1, z1}` 不一样。
- 别在导出脚本里再抄一遍投影公式。
