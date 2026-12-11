-- 吸格和占地格。下面的数是拾荒日记的手感，项目启动时直接改字段。
local Grid = {}
local ROUND_OFF = 1e-9 -- 米，吸附坐标正好相差一个容差时，两种比较方向应得到同一结果

Grid.SIZE = 0.5          -- 地上格子；台面也按它分格（TopCells）
Grid.TOP_SLACK = 0.05    -- 小件比台面格子宽出不超过这么多，还算占一格
Grid.WALL_X = 0.25       -- 墙上沿墙吸格
Grid.WALL_Y = 0.05       -- 墙上高度吸格
Grid.WALL_MIN = 0.2      -- 挂件底边离地至少这么高
Grid.WALL_TOUCH = 0.02   -- 挂件跟门窗洞、跟同一面墙上别的挂件，交叠超过这么多才算挡
Grid.CELL_CLEAR = 0.3    -- 建格子时每格往上这么高不能被面板压着
Grid.WALL_SLACK = 0.1    -- 地上的东西能轻蹭墙面这么深
Grid.SEEN_HEIGHT = 0.3   -- 判格子看不看得见时，除了格子中心再试这么高的一点

---@param v number
---@param step number
---@return number
function Grid.Snap(v, step)
    return math.floor(v / step + 0.5) * step
end

---@param boxes IsoBox[]
---@return number x0, number z0, number x1, number z1
function Grid.Bounds(boxes)
    local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
    for _, box in ipairs(boxes) do
        x0, x1 = math.min(x0, box[1]), math.max(x1, box[4])
        z0, z1 = math.min(z0, box[3]), math.max(z1, box[6])
    end
    return x0, z0, x1, z1
end

---@param boxes IsoBox[]
---@return integer nx, integer nz
function Grid.CellsOf(boxes)
    local x0, z0, x1, z1 = Grid.Bounds(boxes)
    local size = Grid.SIZE
    return math.max(1, math.ceil((x1 - x0) / size - 1e-6)), math.max(1, math.ceil((z1 - z0) / size - 1e-6))
end

-- 台面分格，跟地上一样大约 SIZE 一格：长宽各四舍五入成整数格（至少一格），均分整张台面。
---@param hw number 台面宽（x）
---@param hd number 台面深（z）
---@return integer nx, integer nz, number cw, number cd
function Grid.TopCells(hw, hd)
    local nx = math.max(1, math.floor(hw / Grid.SIZE + 0.5))
    local nz = math.max(1, math.floor(hd / Grid.SIZE + 0.5))
    return nx, nz, hw / nx, hd / nz
end

-- 小件在台面一条轴上占几格。
---@param size number 小件这条边多长
---@param cell number 台面一格多长
---@return integer
function Grid.TopSpan(size, cell)
    return math.max(1, math.ceil((size - Grid.TOP_SLACK) / cell - 1e-6))
end

---@param boxes IsoBox[]
---@param x number
---@param z number
---@return number, number
function Grid.SnapCenter(boxes, x, z)
    local size = Grid.SIZE
    local nx, nz = Grid.CellsOf(boxes)
    local hx, hz = nx * size / 2, nz * size / 2
    return Grid.Snap(x - hx, size) + hx, Grid.Snap(z - hz, size) + hz
end

---@param boxes IsoBox[]
---@param x number
---@param z number
---@param turn? integer 使用未转向的方块时传入
---@return integer ix0, integer iz0, integer nx, integer nz
function Grid.FootCells(boxes, x, z, turn)
    local size = Grid.SIZE
    local nx, nz = Grid.CellsOf(boxes)
    if turn and turn & 1 ~= 0 then nx, nz = nz, nx end
    return math.floor((x - nx * size / 2) / size + 0.5), math.floor((z - nz * size / 2) / size + 0.5), nx, nz
end

-- 同一轴上，a 靠近镜头为 1，b 靠近为 -1。nil 表示穿入超过容差，0 表示两侧都在容差内。
---@param lo number
---@param hi number
---@param b0 number
---@param b1 number
---@param tolerance number
---@return integer?
function Grid.ContactSide(lo, hi, b0, b1, tolerance)
    tolerance = tolerance + ROUND_OFF
    local near = lo >= b1 - tolerance
    local far = b0 >= hi - tolerance
    if near ~= far then return near and 1 or -1 end
    if near then return 0 end
    return nil
end

---@param lo number
---@param hi number
---@param b0 number
---@param b1 number
---@return boolean
function Grid.Grazes(lo, hi, b0, b1)
    -- 比宽限还窄的占地沿用原来的放行规则；嵌在面板内部时，这一轴不能决定前后。
    return hi <= lo + Grid.WALL_SLACK + ROUND_OFF or Grid.ContactSide(lo, hi, b0, b1, Grid.WALL_SLACK) ~= nil
end

return Grid
