-- 等距投影：世界 (x, y 朝上, z) → 画布 (sx, sy)。sx = a·(x − z)，sy = b·(x + z) − h·y。
-- x、z 越大、y 越高离镜头越近。遮挡、摆放、点选、拖动反算都只读这一份，项目启动时 Set 一次。
--   米制 a = √½、b = √½/2、h = √3/2（默认，拾荒日记）；像素画布例如 Set{ a = 64, b = 32, h = 80 }。
-- 方块投到画布是六边形，沿三条轴各占一段：u = x − z，p = 2b·x − h·y，q = 2b·z − h·y（Axes）。
local Proj = {}

---@class IsoProjConfig
---@field a number 世界 1 单位在画布上横向占多少
---@field b number 世界 1 单位在画布上纵向（地面斜向）占多少
---@field h number 竖直 1 单位在画布上占多少

---@param cfg IsoProjConfig
function Proj.Set(cfg)
    Proj.a, Proj.b, Proj.h = cfg.a, cfg.b, cfg.h
    Proj.b2 = 2 * cfg.b
end

Proj.Set({ a = math.sqrt(0.5), b = math.sqrt(0.5) / 2, h = math.sqrt(3) / 2 })

---@param x number
---@param y number
---@param z number
---@return number sx, number sy
function Proj.Project(x, y, z)
    return Proj.a * (x - z), Proj.b * (x + z) - Proj.h * y
end

-- 画布点 → 高度 y 那层水平面上的世界 x, z。
---@param sx number
---@param sy number
---@param y number
---@return number x, number z
function Proj.Ground(sx, sy, y)
    local d, s = sx / Proj.a, (sy + Proj.h * y) / Proj.b
    return (s + d) / 2, (s - d) / 2
end

-- 画布点 → 竖直墙面上的位置。axis = "x"：墙沿 x 走、立在 z = plane；"z"：沿 z 走、立在 x = plane。
-- 返回沿墙坐标和高度 y。
---@param sx number
---@param sy number
---@param axis "x"|"z"
---@param plane number
---@return number along, number y
function Proj.OnWall(sx, sy, axis, plane)
    local along = axis == "x" and plane + sx / Proj.a or plane - sx / Proj.a
    return along, (Proj.b * (along + plane) - sy) / Proj.h
end

-- 六边形三轴上的坐标（见文件头）。
---@param x number
---@param y number
---@param z number
---@return number u, number p, number q
function Proj.Axes(x, y, z)
    return x - z, Proj.b2 * x - Proj.h * y, Proj.b2 * z - Proj.h * y
end

return Proj
