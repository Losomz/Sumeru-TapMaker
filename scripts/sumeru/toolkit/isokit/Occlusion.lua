-- 谁挡谁：只看世界方块，不看图。物体只交方块和 rank，先后全由这里排。
--   1. 两件在屏幕上有重叠才排。方块投到屏幕上是个六边形，三个方向上各占一段，三段都交叠才算重叠；只是贴着不算。
--      对物体的要求：图必须装在自己方块的投影里（出图管线 isokit.fit_scale 保证），图碰得到就一定排得上。
--      两件摆放的东西（placed）按原方块判；碰到结构面板时每个方块先往里收 TOUCH（墙脚压着地板边那几厘米不算）。
--   2. 先看严格分开的轴，再看接触面。只有能轻蹭结构边缘的摆件使用水平宽限。
--   3. 分不开（穿插）时顶更低的在后；再一样按 rank。
--   一件东西有几个方块时，把重叠的每一对的结论加起来。
local Grid = require("sumeru.toolkit.isokit.Grid")
local Proj = require("sumeru.toolkit.isokit.Proj")
local Occlusion = {}

---@alias IsoBox [number, number, number, number, number, number] x0 y0 z0 x1 y1 z1（世界单位，y 朝上）

---@class IsoDrawable
---@field key string
---@field boxes IsoBox[]
---@field rank number 分不出前后时的先后，小的先画
---@field contactKind "panel"|"placed"|nil 非支撑结构面板，或摆放时允许轻蹭面板的道具

---@class IsoMotionGraph
---@field items IsoDrawable[]
---@field moving table<IsoDrawable, {boxes: IsoBox[]}>
---@field pairs {a: IsoDrawable, b: IsoDrawable, last: integer?}[]
---@field behind table<IsoDrawable, table<IsoDrawable, boolean>>
---@field projections table<IsoBox, IsoHex>
---@field exacts table<IsoBox, IsoHex>

local TOUCH = 0.02 -- 判重叠前每个方块往里收这么多：墙脚压着地板边那几厘米不算重叠
local EPS = 1e-4
local DEPTH_AXES = { 1, 3, 2 }
Occlusion.TOUCH = TOUCH

local function inset(lo, hi, touch)
    if hi - lo < 2 * touch then
        local mid = (lo + hi) * 0.5
        return mid, mid
    end
    return lo + touch, hi - touch
end

---@alias IsoHex [number, number, number, number, number, number] 投影六边形沿三条轴的最小、最大值

---@param box IsoBox
---@param touch number 每边往里收多少
---@return IsoHex
local function projectBox(box, touch)
    local x0, x1 = inset(box[1], box[4], touch)
    local y0, y1 = inset(box[2], box[5], touch)
    local z0, z1 = inset(box[3], box[6], touch)
    local b2, h = Proj.b2, Proj.h
    return { x0 - z1, x1 - z0, b2 * x0 - h * y1, b2 * x1 - h * y0,
        b2 * z0 - h * y1, b2 * z1 - h * y0 }
end

local function overlaps(a, b)
    return a[1] < b[2] - EPS and b[1] < a[2] - EPS
        and a[3] < b[4] - EPS and b[3] < a[4] - EPS
        and a[5] < b[6] - EPS and b[5] < a[6] - EPS
end

---@param a IsoBox
---@param b IsoBox
---@return boolean
function Occlusion.Overlap(a, b)
    return overlaps(projectBox(a, TOUCH), projectBox(b, TOUCH))
end

local function contactSide(a, b, tolerance, axisCount)
    for i = 1, axisCount do
        local k = DEPTH_AXES[i]
        local side = Grid.ContactSide(a[k], a[k + 3], b[k], b[k + 3], tolerance)
        if side and side ~= 0 then return side end
    end
end

-- 只要有一个轴真正分开，就优先于另一轴的轻微压边（例如台面上方的物件）。
---@param a IsoBox
---@param b IsoBox
---@param panelGraze boolean?
---@return integer
local function front(a, b, panelGraze)
    local side = contactSide(a, b, EPS, 3) or contactSide(a, b, TOUCH, 3)
        or (panelGraze and contactSide(a, b, Grid.WALL_SLACK, 2))
    if side then return side end
    if math.abs(a[5] - b[5]) > EPS then return a[5] > b[5] and 1 or -1 end
    return 0
end

-- 两件东西：a 在前 1，b 在前 -1，没重叠 nil，分不出 0。
---@param a IsoBox[]
---@param b IsoBox[]
---@param panelGraze boolean? 一件是非支撑面板，另一件按地面或台面摆放
---@param projections table<IsoBox, IsoHex>? 本次排序中已经投影过的方块（跟 exact 同一种收法）
---@param exact boolean? 两件都是摆放的家具：按原方块判重叠，不往里收
---@return integer?
function Occlusion.Relation(a, b, panelGraze, projections, exact)
    local touch = exact and 0 or TOUCH
    local total, touched = 0, false
    for _, ba in ipairs(a) do
        local pa = projections and projections[ba] or projectBox(ba, touch)
        for _, bb in ipairs(b) do
            local pb = projections and projections[bb] or projectBox(bb, touch)
            if overlaps(pa, pb) then
                touched = true
                total = total + front(ba, bb, panelGraze)
            end
        end
    end
    if not touched then return nil end
    return total > 0 and 1 or (total < 0 and -1 or 0)
end

-- 世界里的点 (x, y, z) 投到屏幕上，落不落在方块投影（六边形）里面。
---@param b IsoBox
---@param x number
---@param y number
---@param z number
---@return boolean
function Occlusion.Covers(b, x, y, z)
    local b2, h = Proj.b2, Proj.h
    local a, p, q = Proj.Axes(x, y, z)
    return a > b[1] - b[6] and a < b[4] - b[3]
        and p > b2 * b[1] - h * b[5] and p < b2 * b[4] - h * b[2]
        and q > b2 * b[3] - h * b[5] and q < b2 * b[6] - h * b[2]
end

-- 两个方块穿插（收进 TOUCH 以后还有共同的体积）。道具挪动时拿它判断撞没撞上。
---@param a IsoBox
---@param b IsoBox
---@return boolean
function Occlusion.Intersect(a, b)
    for axis = 1, 3 do
        if Grid.ContactSide(a[axis], a[axis + 3], b[axis], b[axis + 3], TOUCH) ~= nil then return false end
    end
    return true
end

-- 被挡的先画。同 rank 和成环时沿用原始输入顺序。
local function drawOrder(items, behind)
    ---@type IsoDrawable[]
    local order = {}
    ---@type table<IsoDrawable, boolean>
    local left = {}
    for _, item in ipairs(items) do left[item] = true end
    for _ = 1, #items do
        ---@type IsoDrawable?
        local pick, fallback = nil, nil
        for _, item in ipairs(items) do
            if left[item] then
                if not fallback or item.rank < fallback.rank then fallback = item end
                local ready = true
                for other in pairs(behind[item]) do
                    if left[other] then
                        ready = false
                        break
                    end
                end
                if ready and (not pick or item.rank < pick.rank) then pick = item end
            end
        end
        local chosen = pick or fallback
        if not chosen then break end
        order[#order + 1] = chosen
        left[chosen] = nil
    end
    return order
end

local function projectItem(item, projections, exacts)
    for _, box in ipairs(item.boxes) do
        projections[box] = projectBox(box, TOUCH)
        if item.contactKind == "placed" then exacts[box] = projectBox(box, 0) end
    end
end

local function relation(a, b, projections, exacts)
    local graze = (a.contactKind == "panel" and b.contactKind == "placed")
        or (a.contactKind == "placed" and b.contactKind == "panel")
    local exact = a.contactKind == "placed" and b.contactKind == "placed"
    local r = Occlusion.Relation(a.boxes, b.boxes, graze, exact and exacts or projections, exact)
    if r == 0 then return a.rank > b.rank and 1 or -1 end
    return r
end

---@param items IsoDrawable[]
---@param moving table<IsoDrawable, {boxes: IsoBox[]}>? 绘制对象对应提供实时方块的位置源。
---@return IsoDrawable[]
---@return IsoMotionGraph?
function Occlusion.Sort(items, moving)
    local behind, projections, exacts = {}, {}, {}
    local tracked = moving and {} or nil
    if moving then
        -- 动态对象可能替换而非改写方块，旧投影应随方块一同释放。
        setmetatable(projections, {__mode="k"})
        setmetatable(exacts, {__mode="k"})
    end
    for _, item in ipairs(items) do
        behind[item] = {}
        projectItem(item, projections, exacts)
    end
    for i, a in ipairs(items) do
        for j = i + 1, #items do
            local b = items[j]
            local r = relation(a, b, projections, exacts)
            if r == 1 then behind[a][b] = true elseif r == -1 then behind[b][a] = true end
            if tracked and (moving[a] or moving[b]) then
                tracked[#tracked+1] = {a=a, b=b, last=r}
            end
        end
    end
    local order = drawOrder(items, behind)
    if not tracked then return order end
    ---@cast moving -nil
    ---@type IsoMotionGraph
    local graph = {items=items, moving=moving, pairs=tracked, behind=behind, projections=projections, exacts=exacts}
    return order, graph
end

--- 场景结构不变时，只重算含移动对象的那部分关系。关系全相同可沿用上一帧顺序。
---@param graph IsoMotionGraph
---@param order IsoDrawable[]
---@return IsoDrawable[]
function Occlusion.UpdateMoving(graph, order)
    for item, source in pairs(graph.moving) do
        item.boxes = source.boxes
        projectItem(item, graph.projections, graph.exacts)
    end
    local changed = false
    for _, pair in ipairs(graph.pairs) do
        local a, b = pair.a, pair.b
        local r = relation(a, b, graph.projections, graph.exacts)
        if r ~= pair.last then
            graph.behind[a][b] = r == 1 or nil
            graph.behind[b][a] = r == -1 or nil
            pair.last = r
            changed = true
        end
    end
    if changed then return drawOrder(graph.items, graph.behind) end
    return order
end

return Occlusion
