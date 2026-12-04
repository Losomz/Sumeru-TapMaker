-- 物体的图怎么贴进世界：锚点、画框、多档清晰度、点选。只做数学，不碰引擎。
--   锚点 = 方块底面中心投影（Anchor）。图都相对锚点放，单位是画布单位（Proj 投出来的那种）。
--   画框图 IsoArt：{ path, origin = {x, y}, size = {w, h} 像素, ppm 每单位多少像素, lods = {更小的档…} }。
--     对物体的要求：画框要装在自己方块的投影里（出图管线 isokit.fit_scale 保证），遮挡只看方块。
--   立牌图 IsoCard：{ path, size, kind = "wall"/"flat"/nil, w, h, d, pixelsPerMeter, anchor, trim }，
--     wall 贴墙、flat 铺地、nil 按 anchor 像素立着；trim 是图里有内容的那块。
--   点选网格 IsoHitGrid：{ x0, y0, cell, cols, rows, bits }，bits 每行一个 "0101…" 字符串。
local Proj = require("sumeru.toolkit.isokit.Proj")

local Sprite = {}

---@class IsoArt
---@field path string
---@field origin [number, number]
---@field size [number, number]
---@field ppm number
---@field lods table[]?

---@class IsoHitGrid
---@field x0 number
---@field y0 number
---@field cell number
---@field cols integer
---@field rows integer
---@field bits string[]

---@class IsoCardFrame 图的单位方形 → 相对锚点的画布坐标：(u, v) ↦ (x + u·ax + v·bx, y + u·ay + v·by)
---@field x number
---@field y number
---@field ax number
---@field ay number
---@field bx number
---@field by number
---@field l number trim 在整图里的左、上、宽、高（0–1）
---@field t number
---@field w number
---@field h number

-- 一组方块的锚点：底面中心 x、底 y、中心 z，外加顶 y。
---@param boxes IsoBox[]
---@return number x, number y, number z, number top
function Sprite.Anchor(boxes)
    local x0, y0, z0, x1, y1, z1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
    for _, b in ipairs(boxes) do
        x0, y0, z0 = math.min(x0, b[1]), math.min(y0, b[2]), math.min(z0, b[3])
        x1, y1, z1 = math.max(x1, b[4]), math.max(y1, b[5]), math.max(z1, b[6])
    end
    return (x0 + x1) / 2, y0, (z0 + z1) / 2, y1
end

-- 画框图占的矩形（相对锚点，画布单位）。
---@param art IsoArt
---@return number x, number y, number w, number h
function Sprite.Rect(art)
    return art.origin[1], art.origin[2], art.size[1] / art.ppm, art.size[2] / art.ppm
end

-- 挑清晰度：画布上每单位要 pixels 像素时，用最小的够清楚的那档（lods 从大到小排）。
---@param art table
---@param pixels number
---@return table
function Sprite.Level(art, pixels)
    local chosen = art
    for _, level in ipairs(art.lods or {}) do
        if (level.pixelsPerMeter or level.density) >= pixels then chosen = level end
    end
    return chosen
end

---@param hit IsoHitGrid
---@param x number 相对锚点的画布坐标
---@param y number
---@return boolean
function Sprite.HitGrid(hit, x, y)
    local col = 1 + math.floor((x - hit.x0) / hit.cell)
    local row = 1 + math.floor((y - hit.y0) / hit.cell)
    local bits = hit.bits[row]
    return col >= 1 and col <= hit.cols and row >= 1 and row <= hit.rows and bits ~= nil and bits:sub(col, col) == "1"
end

---@type table<table, table<integer, IsoCardFrame>>
local frames = setmetatable({}, { __mode = "k" })

-- 立牌图的画框，画、取景、点选共用。flip 是左右翻（朝向 1、3）。
---@param card table
---@param flip boolean?
---@return IsoCardFrame
function Sprite.Frame(card, flip)
    local sides = frames[card]
    if not sides then
        sides = {} --[[@as table<integer, IsoCardFrame>]]
        frames[card] = sides
    end
    local side = flip and 2 or 1
    if sides[side] then return sides[side] end
    local iw, ih = card.size[1], card.size[2]
    local x, y, ax, ay, bx, by
    if card.kind == "wall" or card.kind == "flat" then
        ax, ay = Proj.Project(card.w, 0, 0)
        if card.kind == "wall" then
            bx, by = Proj.Project(0, -card.h, 0)
            x, y = -ax/2-bx, -ay/2-by
        else
            bx, by = Proj.Project(0, 0, card.d)
            x, y = -(ax+bx)/2, -(ay+by)/2
        end
    else
        local k = card.pixelsPerMeter
        ax, ay, bx, by = iw/k, 0, 0, ih/k
        x, y = -card.anchor[1]/k, -card.anchor[2]/k
    end
    if flip then x, ax, bx = -x, -ax, -bx end
    local trim = card.trim or {0, 0, iw, ih}
    local l, t, w, h = trim[1]/iw, trim[2]/ih, (trim[3]-trim[1])/iw, (trim[4]-trim[2])/ih
    local f = {x=x, y=y, ax=ax, ay=ay, bx=bx, by=by, l=l, t=t, w=w, h=h} --[[@as IsoCardFrame]]
    sides[side] = f
    return f
end

-- 立牌图在画布上的外接矩形（相对锚点）。
---@return number x, number y, number w, number h
function Sprite.FrameRect(card, flip)
    local f = Sprite.Frame(card, flip)
    return f.x + math.min(0,f.ax) + math.min(0,f.bx), f.y + math.min(0,f.ay) + math.min(0,f.by),
        math.abs(f.ax) + math.abs(f.bx), math.abs(f.ay) + math.abs(f.by)
end

-- 画布上一点（相对锚点）落在立牌图哪儿：返回整图里的 u, v（0–1），落在画框外返回 nil。看不看透明由项目查像素。
---@return number?, number?
function Sprite.UV(card, flip, x, y)
    local f = Sprite.Frame(card, flip)
    local dx, dy = x-f.x, y-f.y
    local det = f.ax*f.by-f.ay*f.bx
    local u, v = (dx*f.by-dy*f.bx)/det, (dy*f.ax-dx*f.ay)/det
    if u < 0 or v < 0 or u >= 1 or v >= 1 then return nil end
    return f.l + u*f.w, f.t + v*f.h
end

return Sprite
