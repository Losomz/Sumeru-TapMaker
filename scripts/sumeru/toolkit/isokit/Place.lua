-- 摆放规则：东西只交定义（方块、能转的朝向、放地上/台面/墙上）和想放的位置，能不能放、吸到哪由这里定。
--   地上按格子：一格只站一件（flat 层另算），占地往上取整；台面上只放 small；墙上避开门窗洞和同墙挂件。
--   Check 只问不改；Put / Move / Turn 改板子，带着台面上的东西一起挪。放不下返回原因 id，Why 给文案。
local Space = require("sumeru.toolkit.isokit.Space")
local Grid = require("sumeru.toolkit.isokit.Grid")
local Occlusion = require("sumeru.toolkit.isokit.Occlusion")
local Orient = require("sumeru.toolkit.isokit.Orient")

local Place = {}
local EPS = 1e-6

---@class IsoPropDef
---@field name string?
---@field layer "stand"|"flat"|"wall"
---@field w number?
---@field d number?
---@field h number?
---@field top number?
---@field small boolean?
---@field turns integer[]
---@field boxes IsoBox[]?

---@class IsoPose
---@field on "floor"|"top"|"wall"
---@field x number
---@field y number? 地上由 Check 填，占地或墙面校验后有值
---@field z number
---@field turn integer
---@field host string?
---@field wall string?

---@class IsoEntry
---@field key string
---@field def IsoPropDef
---@field pose IsoPose
---@field boxes IsoBox[]
---@field pinned boolean?

---@alias IsoOccupancy table<integer, table<integer, string>>

---@class IsoBoard
---@field geo IsoSpace
---@field items table<string, IsoEntry>
---@field order string[]
---@field stand IsoOccupancy
---@field flat IsoOccupancy

---@param geo IsoSpace
---@return IsoBoard
function Place.New(geo)
    return { geo = geo, items = {}, order = {}, stand = {}, flat = {} }
end

---@param boxes IsoBox[]
---@param turn integer
---@param x number
---@param y number
---@param z number
---@return IsoBox[]
local function worldBoxes(boxes, turn, x, y, z)
    local out = Orient.Boxes(boxes, turn)
    for _, b in ipairs(out) do
        b[1], b[2], b[3] = b[1] + x, b[2] + y, b[3] + z
        b[4], b[5], b[6] = b[4] + x, b[5] + y, b[6] + z
    end
    return out
end

---@param wall IsoWall
---@param def IsoPropDef
---@param x number
---@param y number
---@return number, number, number, number
local function wallRange(wall, def, x, y)
    local halfW, halfH = assert(def.w) / 2, assert(def.h) / 2
    local centerY = wall.floorY + y
    return x - halfW, x + halfW, centerY - halfH, centerY + halfH
end

---@param board IsoBoard
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoBox[]
function Place.WorldBoxes(board, def, pose)
    if pose.on == "wall" then
        local wall = board.geo.wallById[assert(pose.wall)]
        local a0, a1, v0, v1 = wallRange(wall, def, pose.x, assert(pose.y))
        local p, q = wall.plane, wall.plane + assert(def.d)
        if wall.axis == "x" then return { { a0, v0, p, a1, v1, q } } end
        return { { p, v0, a0, q, v1, a1 } }
    end
    local boxes = assert(def.boxes)
    if pose.on == "top" then
        local host = board.items[assert(pose.host)]
        local h = host.pose
        return worldBoxes(boxes, pose.turn, h.x + pose.x, assert(h.y) + assert(host.def.top), h.z + pose.z)
    end
    return worldBoxes(boxes, pose.turn, pose.x, assert(pose.y), pose.z)
end

---@param geo IsoSpace
---@param boxes IsoBox[]
---@param wallId? string 墙挂件跳过这面墙，对余下面板直接查穿插
local function hitsPanel(geo, boxes, wallId)
    for _, a in ipairs(boxes) do
        if Space.HitsPanel(geo, a, wallId) then return true end
    end
    return false
end

---@param board IsoBoard
---@param key string
---@param boxes IsoBox[]
---@param host? string
---@param skip? table<string, boolean> 这些不按方块判（同一张台面上的按格子判过了）
---@return string?
local function hitItem(board, key, boxes, host, skip)
    for _, otherKey in ipairs(board.order) do
        local other = board.items[otherKey]
        if otherKey ~= key and otherKey ~= host and other.def.layer ~= "flat" and not (skip and skip[otherKey]) then
            local otherBoxes = other.boxes
            for i = 1, #boxes do
                local a = boxes[i]
                for j = 1, #otherBoxes do
                    if Occlusion.Intersect(a, otherBoxes[j]) then return otherKey end
                end
            end
        end
    end
    return nil
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoPose?, string?, string?
local function checkFloor(board, key, def, pose)
    if not def.boxes then return nil, "nofit" end
    local size = Grid.SIZE
    local ix0, iz0, nx, nz = Grid.FootCells(def.boxes, pose.x, pose.z, pose.turn)
    local x, z = ix0 * size + nx * size / 2, iz0 * size + nz * size / 2
    local y
    for ix = ix0, ix0 + nx - 1 do
        local col = board.geo.cellAt[ix]
        for iz = iz0, iz0 + nz - 1 do
            local cell = col and col[iz]
            if not cell or (y and math.abs(cell.y - y) > EPS) then return nil, "nofit" end
            y = y or cell.y
        end
    end
    local base = assert(y)
    local foot = { ix0 * size, base, iz0 * size, (ix0 + nx) * size, base + Grid.CELL_CLEAR, (iz0 + nz) * size }
    if Space.HitsPanel(board.geo, foot) then return nil, "wall" end
    local boxes = worldBoxes(def.boxes, pose.turn, x, base, z)
    if hitsPanel(board.geo, boxes) then return nil, "high" end
    local occ = def.layer == "flat" and board.flat or board.stand
    for ix = ix0, ix0 + nx - 1 do
        local col = occ[ix]
        for iz = iz0, iz0 + nz - 1 do
            local by = col and col[iz]
            if by and by ~= key then return nil, "taken", by end
        end
    end
    if def.layer ~= "flat" then
        local by = hitItem(board, key, boxes)
        if by then return nil, "taken", by end
    end
    return { on = "floor", x = x, y = base, z = z, turn = pose.turn }
end

-- 台面格子跟地上一样：台面按 Grid.TopCells 均分成大约 0.5 米的格，小件占整格（Grid.TopSpan），
-- 中心在占的那几格正中。同一张台面上的东西按格子判占没占，不按方块。

---@class IsoTopSpot
---@field x number 中心，相对台面中心
---@field z number
---@field ix integer 占的第一格（从 0 数）
---@field iz integer
---@field kx integer 占几格
---@field kz integer

-- 小件在这张台面上能落的位置（先 z 后 x 从小到大）。只看尺寸，不管台面上已经有什么；自动摆、拖动、画格子都用它。
---@param host IsoPropDef 台面那件
---@param hostTurn integer
---@param def IsoPropDef 要放上去的小件
---@param turn integer
---@return IsoTopSpot[]
function Place.TopSpots(host, hostTurn, def, turn)
    local hw, hd = Orient.Size(assert(host.w), assert(host.d), hostTurn)
    local cw, cd = Orient.Size(assert(def.w), assert(def.d), turn)
    local nx, nz, sx, sz = Grid.TopCells(hw, hd)
    local kx, kz = Grid.TopSpan(cw, sx), Grid.TopSpan(cd, sz)
    local spots = {}
    for iz = 0, nz - kz do
        for ix = 0, nx - kx do
            spots[#spots + 1] = {
                x = -hw / 2 + (ix + kx / 2) * sx, z = -hd / 2 + (iz + kz / 2) * sz,
                ix = ix, iz = iz, kx = kx, kz = kz,
            }
        end
    end
    return spots
end

-- 离 (x, z) 最近的落点（吸格）；这件比台面还大就是 nil。
---@param host IsoPropDef
---@param hostTurn integer
---@param def IsoPropDef
---@param turn integer
---@param x number 相对台面中心
---@param z number
---@return IsoTopSpot?
function Place.TopSpot(host, hostTurn, def, turn, x, z)
    local best, bestD
    for _, s in ipairs(Place.TopSpots(host, hostTurn, def, turn)) do
        local d = (s.x - x) ^ 2 + (s.z - z) ^ 2
        if not bestD or d < bestD - EPS then best, bestD = s, d end
    end
    return best
end

---@param a IsoTopSpot
---@param b IsoTopSpot
local function spotsOverlap(a, b)
    return a.ix < b.ix + b.kx and b.ix < a.ix + a.kx and a.iz < b.iz + b.kz and b.iz < a.iz + a.kz
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoPose?, string?, string?
local function checkTop(board, key, def, pose)
    local host = pose.host and pose.host ~= key and board.items[pose.host]
    if not host or not host.def.top or host.pose.on ~= "floor" then return nil, "host" end
    if def.small ~= true then return nil, "small" end
    local hdef, hturn = host.def, host.pose.turn
    local spot = Place.TopSpot(hdef, hturn, def, pose.turn, pose.x, pose.z)
    if not spot then return nil, "nofit" end
    ---@type IsoPose
    local snapped = { on = "top", host = pose.host, x = spot.x, y = 0, z = spot.z, turn = pose.turn }
    local boxes = Place.WorldBoxes(board, def, snapped)
    if hitsPanel(board.geo, boxes) then return nil, "high" end
    local siblings = {}
    for _, otherKey in ipairs(board.order) do
        local other = board.items[otherKey]
        local op = other.pose
        if otherKey ~= key and op.on == "top" and op.host == pose.host then
            local at = Place.TopSpot(hdef, hturn, other.def, op.turn, op.x, op.z)
            if at and spotsOverlap(spot, at) then return nil, "taken", otherKey end
            siblings[otherKey] = true
        end
    end
    local by = hitItem(board, key, boxes, pose.host, siblings)
    if by then return nil, "taken", by end
    return snapped
end

local function overlapsWall(a0, a1, v0, v1, b0, b1, u0, u1)
    return math.min(a1, b1) - math.max(a0, b0) > Grid.WALL_TOUCH
        and math.min(v1, u1) - math.max(v0, u0) > Grid.WALL_TOUCH
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoPose?, string?, string?
local function checkWall(board, key, def, pose)
    local wall = pose.wall and board.geo.wallById[pose.wall]
    if not wall then return nil, "nofit" end
    local x, y = Grid.Snap(pose.x, Grid.WALL_X), Grid.Snap(assert(pose.y), Grid.WALL_Y)
    local a0, a1, v0, v1 = wallRange(wall, def, x, y)
    if a0 < wall.lo - EPS or a1 > wall.hi + EPS then return nil, "nofit" end
    if y - assert(def.h) / 2 < Grid.WALL_MIN - EPS or v1 > wall.top + EPS then return nil, "band" end
    for _, h in ipairs(wall.holes) do
        if overlapsWall(a0, a1, v0, v1, h.lo, h.hi, h.y0, h.y1) then return nil, "hole" end
    end
    ---@type IsoPose
    local snapped = { on = "wall", wall = wall.id, x = x, y = y, z = 0, turn = Orient.WallTurn(wall.axis) }
    local boxes = Place.WorldBoxes(board, def, snapped)
    if hitsPanel(board.geo, boxes, wall.id) then return nil, "high" end
    for _, otherKey in ipairs(board.order) do
        local other = board.items[otherKey]
        if otherKey ~= key and other.pose.wall == wall.id then
            local b0, b1, u0, u1 = wallRange(wall, other.def, other.pose.x, assert(other.pose.y))
            if overlapsWall(a0, a1, v0, v1, b0, b1, u0, u1) then return nil, "taken", otherKey end
        end
    end
    -- 同墙的二维重叠未过阈值时，仍需检查三维方块
    local by = hitItem(board, key, boxes)
    if by then return nil, "taken", by end
    return snapped
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoPose?, string?, string?
function Place.Check(board, key, def, pose)
    if pose.on == "floor" then return checkFloor(board, key, def, pose) end
    if pose.on == "top" then return checkTop(board, key, def, pose) end
    if pose.on == "wall" then return checkWall(board, key, def, pose) end
    return nil, "nofit"
end

---@param def IsoPropDef
---@param pose IsoPose
---@return integer, integer, integer, integer
local function footprint(def, pose)
    return Grid.FootCells(assert(def.boxes), pose.x, pose.z, pose.turn)
end

---@param board IsoBoard
---@param entry IsoEntry
local function record(board, entry)
    board.items[entry.key] = entry
    if entry.pose.on ~= "floor" then return end
    local ix0, iz0, nx, nz = footprint(entry.def, entry.pose)
    local occ = entry.def.layer == "flat" and board.flat or board.stand
    for ix = ix0, ix0 + nx - 1 do
        local col = occ[ix] or {}
        occ[ix] = col
        for iz = iz0, iz0 + nz - 1 do col[iz] = entry.key end
    end
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoPose?, string?, string?
function Place.Put(board, key, def, pose)
    if board.items[key] then error("Placement key already on the board: " .. key) end
    local snapped, why, by = Place.Check(board, key, def, pose)
    if not snapped then return nil, why, by end
    record(board, { key = key, def = def, pose = snapped, boxes = Place.WorldBoxes(board, def, snapped) })
    board.order[#board.order + 1] = key
    return snapped
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param pose IsoPose
---@return IsoPose
function Place.Pin(board, key, def, pose)
    if board.items[key] then error("Placement key already on the board: " .. key) end
    local boxes = Place.WorldBoxes(board, def, pose)
    local x0, z0, x1, z1 = Grid.Bounds(boxes)
    local size = Grid.SIZE
    for _, cell in ipairs(board.geo.cells) do
        local x, z = cell.ix * size, cell.iz * size
        if math.min(x1, x + size) - math.max(x0, x) > EPS
            and math.min(z1, z + size) - math.max(z0, z) > EPS then
            local col = board.stand[cell.ix] or {}
            board.stand[cell.ix] = col
            col[cell.iz] = key
        end
    end
    board.items[key] = { key = key, def = def, pose = pose, boxes = boxes, pinned = true }
    board.order[#board.order + 1] = key
    return pose
end

---@param board IsoBoard
---@param key string
---@return string[]
function Place.Children(board, key)
    local children = {}
    for _, otherKey in ipairs(board.order) do
        local p = board.items[otherKey].pose
        if p.on == "top" and p.host == key then children[#children + 1] = otherKey end
    end
    return children
end

---@param key string
---@param children string[]
---@return table<string, boolean>
local function groupKeys(key, children)
    local keys = { [key] = true }
    for _, child in ipairs(children) do keys[child] = true end
    return keys
end

---@param occ IsoOccupancy
---@param keys table<string, boolean>
---@return IsoOccupancy
local function without(occ, keys)
    local out = {}
    for ix, col in pairs(occ) do
        local keep = {}
        for iz, key in pairs(col) do
            if not keys[key] then keep[iz] = key end
        end
        if next(keep) then out[ix] = keep end
    end
    return out
end

---@param board IsoBoard
---@param key string
---@return string[]
function Place.Remove(board, key)
    if not board.items[key] then return {} end
    local removed = Place.Children(board, key)
    local keys = groupKeys(key, removed)
    table.insert(removed, 1, key)
    for _, k in ipairs(removed) do board.items[k] = nil end
    for i = #board.order, 1, -1 do
        if keys[board.order[i]] then table.remove(board.order, i) end
    end
    board.stand, board.flat = without(board.stand, keys), without(board.flat, keys)
    return removed
end

---@param board IsoBoard
---@param key string
---@return string?
function Place.OwnerOf(board, key)
    local entry = board.items[key]
    if not entry then return nil end
    local pose = entry.pose
    if pose.on == "top" then return Place.OwnerOf(board, assert(pose.host)) end
    if pose.on == "wall" then return board.geo.wallById[assert(pose.wall)].floor end
    local ix, iz = footprint(entry.def, pose)
    local col = board.geo.cellAt[ix]
    local cell = col and col[iz]
    return cell and cell.owner
end

---@param board IsoBoard
---@param key string
---@param target IsoPose
---@param fromTurn? integer
---@return IsoPose?, string?, string?
local function moveGroup(board, key, target, fromTurn)
    local entry = board.items[key]
    local children = Place.Children(board, key)
    local keys = groupKeys(key, children)
    local trial = Place.New(board.geo)
    trial.stand, trial.flat = without(board.stand, keys), without(board.flat, keys)
    for _, k in ipairs(board.order) do
        if not keys[k] then
            trial.items[k] = board.items[k]
            trial.order[#trial.order + 1] = k
        end
    end

    local snapped, why, by = Place.Check(trial, key, entry.def, target)
    if not snapped then return nil, why, by end
    ---@type IsoEntry[]
    local moved = { { key = key, def = entry.def, pose = snapped, boxes = Place.WorldBoxes(trial, entry.def, snapped) } }
    -- 孩子看新宿主的台面。碰撞和占地检查里整组仍然排除。
    trial.items[key] = moved[1]
    for _, child in ipairs(children) do
        local old = board.items[child]
        local p = old.pose
        if fromTurn then
            local x, z = Orient.Offset(p.x, p.z, fromTurn, snapped.turn)
            p = { on = "top", x = x, y = 0, z = z, host = p.host,
                turn = Orient.Child(p.turn, old.def.turns, fromTurn, snapped.turn) }
        end
        local nextPose, childWhy, childBy = Place.Check(trial, child, old.def, p)
        if not nextPose then return nil, childWhy, childBy end
        moved[#moved + 1] = { key = child, def = old.def, pose = nextPose, boxes = Place.WorldBoxes(trial, old.def, nextPose) }
    end
    board.stand, board.flat = trial.stand, trial.flat
    for _, item in ipairs(moved) do record(board, item) end
    return snapped
end

---@param board IsoBoard
---@param key string
---@param pose IsoPose
---@return IsoPose?, string?, string?
function Place.Move(board, key, pose)
    if board.items[key].pinned then return nil, "pinned" end
    return moveGroup(board, key, pose)
end

---@param board IsoBoard
---@param key string
---@return IsoPose?, string?, string?
function Place.Turn(board, key)
    local entry = board.items[key]
    if entry.pinned then return nil, "pinned" end
    local p, def = entry.pose, entry.def
    if p.on == "wall" then return nil, "noturn" end
    local firstWhy, firstBy
    for i, turn in ipairs(Orient.After(def.turns, p.turn)) do
        local x, z = p.x, p.z
        if p.on == "floor" then
            local boxes = assert(def.boxes)
            local nx0, nz0 = Grid.CellsOf(Orient.Boxes(boxes, p.turn))
            local nx1, nz1 = Grid.CellsOf(Orient.Boxes(boxes, turn))
            local step = (turn & 1 ~= 0 and 1 or -1) * Grid.SIZE / 2
            if nx0 % 2 ~= nx1 % 2 then x = x + step end
            if nz0 % 2 ~= nz1 % 2 then z = z + step end
        end
        local snapped, why, by = moveGroup(board, key, { on = p.on, host = p.host, x = x, y = p.y, z = z, turn = turn }, p.turn)
        if snapped then return snapped end
        if i == 1 then firstWhy, firstBy = why, by end
    end
    return nil, firstWhy, firstBy
end

-- 放不下的原因文案，项目可以整张换掉。
Place.WHY = {
    nofit = "这里放不下",
    wall = "会穿墙",
    high = "太高了，放不进",
    hole = "挡着门窗了",
    band = "这面墙挂不下",
    host = "这里没有台面",
    small = "这件太大，放不上台面",
    noturn = "这件不能转",
    pinned = "这件挪不动",
}

---@param why string
---@param name? string
---@return string?
function Place.Why(why, name)
    if why == "taken" then return "被" .. (name or "别的东西") .. "占着" end
    return Place.WHY[why]
end

return Place
