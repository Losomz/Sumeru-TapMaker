-- 镜头：画布（Proj 投出来的单位）→ 屏幕像素，屏幕 = (ox + sx·ppm, oy + sy·ppm)。
-- cam 是任何带 ox、oy、ppm、fitScale 字段的表（舞台自己就行），这里只改这四个字段。
--   Fit 把一块画布范围居中装进屏幕，记下这个比例当最远；Zoom 以某点为中心缩放，最近 maxZoom 倍（默认 4）。
--   双指：一根手指动、另一根不动，按两指距离比缩放、中点跟着平移一半（Pinch）。
local Proj = require("sumeru.toolkit.isokit.Proj")

local Camera = {}

---@class IsoCamera
---@field ox number
---@field oy number
---@field ppm number
---@field fitScale number?

---@param cam IsoCamera
---@param left number 画布范围
---@param top number
---@param right number
---@param bottom number
---@param w number 屏幕大小（像素）
---@param h number
---@param margin number 四边留白（像素）
function Camera.Fit(cam, left, top, right, bottom, w, h, margin)
    local availableW = math.max(1, w - 2 * margin)
    local availableH = math.max(1, h - 2 * margin)
    local ppm = math.min(availableW / (right - left), availableH / (bottom - top))
    cam.fitScale, cam.ppm = ppm, ppm
    cam.ox, cam.oy = (w - (left + right) * ppm) / 2, (h - (top + bottom) * ppm) / 2
end

---@param cam IsoCamera
---@param factor number
---@param x number 缩放中心（屏幕像素）
---@param y number
---@param maxZoom number? 相对 Fit 最多放大几倍，默认 4
function Camera.Zoom(cam, factor, x, y, maxZoom)
    local fit = cam.fitScale
    if not fit then return end
    local ppm = math.max(fit, math.min(cam.ppm * factor, fit * (maxZoom or 4)))
    local ratio = ppm / cam.ppm
    cam.ox, cam.oy = x + (cam.ox - x) * ratio, y + (cam.oy - y) * ratio
    cam.ppm = ppm
end

-- 第一根手指从 (lastX, lastY) 挪到 (x, y)，第二根停在 (otherX, otherY)。
---@param cam IsoCamera
function Camera.Pinch(cam, lastX, lastY, x, y, otherX, otherY)
    local previous = math.sqrt((lastX - otherX)^2 + (lastY - otherY)^2)
    local distance = math.sqrt((x - otherX)^2 + (y - otherY)^2)
    if previous > 0 then
        Camera.Zoom(cam, distance / previous, (lastX + otherX) / 2, (lastY + otherY) / 2)
    end
    cam.ox, cam.oy = cam.ox + (x - lastX) / 2, cam.oy + (y - lastY) / 2
end

-- 世界点 → 屏幕像素。
---@param cam IsoCamera
---@return number, number
function Camera.Screen(cam, x, y, z)
    local sx, sy = Proj.Project(x, y, z)
    return cam.ox + sx * cam.ppm, cam.oy + sy * cam.ppm
end

-- 屏幕像素 → 画布。
---@param cam IsoCamera
---@return number, number
function Camera.Canvas(cam, px, py)
    return (px - cam.ox) / cam.ppm, (py - cam.oy) / cam.ppm
end

-- 屏幕像素 → 高度 y 那层水平面上的世界 x, z。
---@param cam IsoCamera
---@return number x, number z
function Camera.Ground(cam, px, py, y)
    return Proj.Ground((px - cam.ox) / cam.ppm, (py - cam.oy) / cam.ppm, y)
end

return Camera
