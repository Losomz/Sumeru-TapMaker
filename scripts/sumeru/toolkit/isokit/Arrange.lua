-- 自动摆：给一串东西按房间优先级挑空位放下（墙上、台面、地上），离已有的东西远一点；只走 Place.Check，不自己判。
local Grid = require("sumeru.toolkit.isokit.Grid")
local Orient = require("sumeru.toolkit.isokit.Orient")
local Place = require("sumeru.toolkit.isokit.Place")

local Arrange = {}
local EPS = 1e-6
local WALL_HEIGHTS = { 1.5, 1.25, 1.75, 1.0, 2.0, 0.75 }

---@class IsoArrangeOpts
---@field owners string[]
---@field pref integer?
---@field hosts string[]?
---@field walls string[]?
---@field cellOk (fun(cell: IsoCell): boolean)?

---@param a number[]
---@param b number[]
local function before(a, b)
    for i = 1, #a do
        if a[i] ~= b[i] then return a[i] < b[i] end
    end
    return false
end

---@param wall IsoWall
---@param height number
---@return number[]
local function wallHeights(wall, height)
    local step = Grid.WALL_Y
    local heights = {}
    for i, value in ipairs(WALL_HEIGHTS) do heights[i] = value end
    local first = math.ceil((Grid.WALL_MIN + height / 2) / step - EPS)
    local last = math.floor((wall.top - wall.floorY - height / 2) / step + EPS)
    for k = first, last do
        local y = k * step
        local duplicate = false
        for _, value in ipairs(WALL_HEIGHTS) do
            if math.abs(y - value) < EPS then
                duplicate = true
                break
            end
        end
        if not duplicate then heights[#heights + 1] = y end
    end
    return heights
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param ids string[]
---@return IsoPose?
local function wallSpot(board, key, def, ids)
    local step, half = Grid.WALL_X, assert(def.w) / 2
    for _, id in ipairs(ids) do
        local wall = board.geo.wallById[id]
        if wall then
            local first = math.ceil((wall.lo + half) / step - EPS)
            local last = math.floor((wall.hi - half) / step + EPS)
            for _, y in ipairs(wallHeights(wall, assert(def.h))) do
                for k = first, last do
                    local pose = Place.Check(board, key, def, {
                        on = "wall", wall = id, x = k * step, y = y, z = 0, turn = Orient.WallTurn(wall.axis),
                    })
                    if pose then return pose end
                end
            end
        end
    end
    return nil
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param ids string[]
---@param pref integer
---@return IsoPose?
local function topSpot(board, key, def, ids, pref)
    local step = Grid.TOP
    for _, id in ipairs(ids) do
        local host = board.items[id]
        if host and host.def.top and host.pose.on == "floor" then
            local hw, hd = Orient.Size(assert(host.def.w), assert(host.def.d), host.pose.turn)
            ---@type { pose: IsoPose, rank: number[] }[]
            local candidates = {}
            for i, turn in ipairs(def.turns) do
                local cw, cd = Orient.Size(assert(def.w), assert(def.d), turn)
                local x0 = math.ceil((-hw / 2 + cw / 2) / step - EPS)
                local x1 = math.floor((hw / 2 - cw / 2) / step + EPS)
                local z0 = math.ceil((-hd / 2 + cd / 2) / step - EPS)
                local z1 = math.floor((hd / 2 - cd / 2) / step + EPS)
                for kz = z0, z1 do
                    for kx = x0, x1 do
                        candidates[#candidates + 1] = {
                            pose = { on = "top", host = id, x = kx * step, y = 0, z = kz * step, turn = turn },
                            rank = { turn == pref and 0 or 1, kz, kx, i },
                        }
                    end
                end
            end
            table.sort(candidates, function(a, b) return before(a.rank, b.rank) end)
            for _, candidate in ipairs(candidates) do
                local pose = Place.Check(board, key, def, candidate.pose)
                if pose then return pose end
            end
        end
    end
    return nil
end

---@param ix integer
---@param iz integer
---@param nx integer
---@param nz integer
---@param size number
---@return number[]
local function rect(ix, iz, nx, nz, size)
    return { ix * size, iz * size, (ix + nx) * size, (iz + nz) * size }
end

---@param a number[]
---@param occupied number[][]
---@return number
local function distanceScore(a, occupied)
    local nearestSquared = 1
    for _, b in ipairs(occupied) do
        local dx = math.max(0, a[1] - b[3], b[1] - a[3])
        local dz = math.max(0, a[2] - b[4], b[2] - a[4])
        local squared = dx * dx + dz * dz
        if squared == 0 then return 0 end
        nearestSquared = math.min(nearestSquared, squared)
    end
    return math.floor(math.sqrt(nearestSquared) * 100 + 0.5) / 100
end

---@param board IsoBoard
---@param ranks table<string, integer>
---@param key string
---@param flat boolean
---@param ix0 integer
---@param iz0 integer
---@param nx integer
---@param nz integer
---@param cellOk? fun(cell: IsoCell): boolean
---@return integer?
local function floorRank(board, ranks, key, flat, ix0, iz0, nx, nz, cellOk)
    local rank = 0
    local occupancy = flat and board.flat or board.stand
    for ix = ix0, ix0 + nx - 1 do
        local col, stand, occupied = board.geo.cellAt[ix], board.stand[ix], occupancy[ix]
        for iz = iz0, iz0 + nz - 1 do
            local cell = col and col[iz]
            if not cell then return nil end
            local by = occupied and occupied[iz]
            if by and by ~= key then return nil end
            local r = ranks[cell.owner]
            if not r or (flat and stand and stand[iz]) or (cellOk and not cellOk(cell)) then return nil end
            rank = math.max(rank, r)
        end
    end
    return rank
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param ranks table<string, integer>
---@param pref integer
---@param cellOk? fun(cell: IsoCell): boolean
---@return IsoPose?
local function floorSpot(board, key, def, ranks, pref, cellOk)
    local size = Grid.SIZE
    local occupied = {}
    for _, otherKey in ipairs(board.order) do
        local other = board.items[otherKey]
        if otherKey ~= key and other.pose.on == "floor" then
            local p = other.pose
            local ix, iz, nx, nz = Grid.FootCells(assert(other.def.boxes), p.x, p.z, p.turn)
            occupied[#occupied + 1] = rect(ix, iz, nx, nz, size)
        end
    end
    local best, bestRank
    for i, turn in ipairs(def.turns) do
        local nx, nz = Grid.CellsOf(Orient.Boxes(assert(def.boxes), turn))
        for _, cell in ipairs(board.geo.cells) do
            local ix, iz = cell.ix, cell.iz
            local rank = floorRank(board, ranks, key, def.layer == "flat", ix, iz, nx, nz, cellOk)
            if rank then
                -- 距离分最多为 1。能超过当前合法位置才需要算精确分数、再查穿插。
                local order = { rank, -1, turn == pref and 0 or 1, iz * size, ix * size, i }
                if not bestRank or before(order, bestRank) then
                    order[2] = -distanceScore(rect(ix, iz, nx, nz, size), occupied)
                    if not bestRank or before(order, bestRank) then
                        local pose = Place.Check(board, key, def, {
                            on = "floor", x = (ix + nx / 2) * size, z = (iz + nz / 2) * size, turn = turn,
                        })
                        if pose then best, bestRank = pose, order end
                    end
                end
            end
        end
    end
    return best
end

---@param board IsoBoard
---@param key string
---@param def IsoPropDef
---@param opts IsoArrangeOpts
---@return IsoPose?
function Arrange.Spot(board, key, def, opts)
    ---@type table<string, integer>
    local ranks = {}
    for i, owner in ipairs(opts.owners) do ranks[owner] = i end
    if def.layer == "wall" then
        local walls = opts.walls
        if not walls then
            walls = {}
            for _, wall in ipairs(board.geo.data.walls) do
                if ranks[wall.floor] then walls[#walls + 1] = wall.id end
            end
        end
        return wallSpot(board, key, def, walls)
    end
    local pref = opts.pref or 0
    if def.small then
        local hosts = opts.hosts
        if not hosts then
            hosts = {}
            for _, id in ipairs(board.order) do
                local entry = board.items[id]
                if entry.def.top and entry.pose.on == "floor" and ranks[Place.OwnerOf(board, id)] then
                    hosts[#hosts + 1] = id
                end
            end
        end
        local pose = topSpot(board, key, def, hosts, pref)
        if pose then return pose end
    end
    return floorSpot(board, key, def, ranks, pref, opts.cellOk)
end

---@param board IsoBoard
---@param list { key: string, def: IsoPropDef, pref: integer? }[]
---@param opts IsoArrangeOpts
---@return { key: string, pose: IsoPose? }[]
function Arrange.All(board, list, opts)
    local out = {}
    for i, item in ipairs(list) do
        local pose = Arrange.Spot(board, item.key, item.def, {
            owners = opts.owners, pref = item.pref, hosts = opts.hosts, walls = opts.walls,
            cellOk = opts.cellOk,
        })
        if pose then pose = Place.Put(board, item.key, item.def, pose) end
        out[i] = { key = item.key, pose = pose }
    end
    return out
end

return Arrange
