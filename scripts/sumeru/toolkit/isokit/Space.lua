local Grid = require("sumeru.toolkit.isokit.Grid")
local Occlusion = require("sumeru.toolkit.isokit.Occlusion")

-- 房子的结构：面板（墙、柱、屋顶）、能站的面、墙、视角，建出能摆东西的格子。数据由项目给（Build(data)），这里不认房子 id。
--   格子：支撑面和院子按 Grid.SIZE 切，被面板压着的去掉，哪个视角都看不见的去掉（格子中心、往上 SEEN_HEIGHT 两点任一点露出来就留）。
local Space = {}
local PANEL_BIN = 2 -- 世界单位，只用来筛选可能相交的面板

---@class IsoHole
---@field kind string
---@field lo number
---@field hi number
---@field y0 number
---@field y1 number

---@class IsoWall
---@field id string
---@field floor string
---@field axis "x"|"z"
---@field plane number
---@field lo number
---@field hi number
---@field floorY number
---@field top number
---@field views string[]
---@field holes IsoHole[]

---@class IsoView
---@field id string
---@field name string
---@field order string[]

---@class IsoSpaceData
---@field id string
---@field ground number
---@field support string[]
---@field yard number[][]
---@field rank string[]
---@field slots table<string, IsoBox[]>
---@field views IsoView[]
---@field walls IsoWall[]

---@class IsoCell
---@field ix integer
---@field iz integer
---@field y number
---@field owner string

---@class IsoPanel
---@field sid string
---@field box IsoBox

---@class IsoPanelIndex
---@field cols table<integer, table<integer, IsoPanel[]>>
---@field wide IsoPanel[]

---@class IsoSpace
---@field id string
---@field data IsoSpaceData
---@field cells IsoCell[]
---@field cellAt table<integer, table<integer, IsoCell>>
---@field panels IsoPanel[]
---@field panelIndex IsoPanelIndex?
---@field supports IsoPanel[]
---@field panelBoxes table<string, IsoBox[]> 参与摆放碰撞的非支撑面板
---@field wallById table<string, IsoWall>
---@field hidden integer
---@field byOwner table<string, integer>

---@param panels IsoPanel[]
---@return IsoPanelIndex
local function indexPanels(panels)
    local index = { cols = {}, wide = {} }
    for _, panel in ipairs(panels) do
        local b = panel.box
        local x0, x1 = math.floor(b[1] / PANEL_BIN), math.floor(b[4] / PANEL_BIN)
        local z0, z1 = math.floor(b[3] / PANEL_BIN), math.floor(b[6] / PANEL_BIN)
        -- 整屋屋顶这类大面板独存一份，每次查询也只检查一次。
        if (x1 - x0 + 1) * (z1 - z0 + 1) > #panels then
            index.wide[#index.wide + 1] = panel
        else
            for x = x0, x1 do
                local col = index.cols[x] or {}
                index.cols[x] = col
                for z = z0, z1 do
                    local bin = col[z] or {}
                    col[z] = bin
                    bin[#bin + 1] = panel
                end
            end
        end
    end
    return index
end

---@param panels IsoPanel[]
---@param a IsoBox
---@param wallId? string
local function touches(panels, a, wallId)
    for _, panel in ipairs(panels) do
        local b = panel.box
        if panel.sid ~= wallId and Occlusion.Intersect(a, b) and (wallId
            or (not Grid.Grazes(a[1], a[4], b[1], b[4]) and not Grid.Grazes(a[3], a[6], b[3], b[6]))) then
            return true
        end
    end
    return false
end

---@param geo IsoSpace
---@param a IsoBox
---@param wallId? string 墙挂件跳过安装面，对其余面板直接查穿插
---@return boolean
function Space.HitsPanel(geo, a, wallId)
    local index = geo.panelIndex
    if not index then return touches(geo.panels, a, wallId) end
    local x0, x1 = math.floor(a[1] / PANEL_BIN), math.floor(a[4] / PANEL_BIN)
    local z0, z1 = math.floor(a[3] / PANEL_BIN), math.floor(a[6] / PANEL_BIN)
    if (x1 - x0 + 1) * (z1 - z0 + 1) > #geo.panels then return touches(geo.panels, a, wallId) end
    if touches(index.wide, a, wallId) then return true end
    for x = x0, x1 do
        local col = index.cols[x]
        if col then
            for z = z0, z1 do
                local panels = col[z]
                if panels and touches(panels, a, wallId) then return true end
            end
        end
    end
    return false
end

---@param data IsoSpaceData
---@return IsoSpace
function Space.Build(data)
    ---@type IsoSpace
    local geo = {
        id = data.id, data = data, cells = {}, cellAt = {}, panels = {}, supports = {},
        wallById = {}, hidden = 0, byOwner = {}, panelBoxes = {},
    }
    local isSupport = {}
    ---@type { panel: IsoPanel, supportIndex: integer, boxIndex: integer }[]
    local tops = {}
    for supportIndex, sid in ipairs(data.support) do
        isSupport[sid] = true
        for boxIndex, box in ipairs(data.slots[sid] or {}) do
            local panel = { sid = sid, box = box }
            geo.supports[#geo.supports + 1] = panel
            tops[#tops + 1] = { panel = panel, supportIndex = supportIndex, boxIndex = boxIndex }
        end
    end
    local panelSlots = {}
    for sid in pairs(data.slots) do
        if not isSupport[sid] then panelSlots[#panelSlots + 1] = sid end
    end
    table.sort(panelSlots)
    for _, sid in ipairs(panelSlots) do
        local boxes = data.slots[sid]
        geo.panelBoxes[sid] = boxes
        for _, box in ipairs(boxes) do geo.panels[#geo.panels + 1] = { sid = sid, box = box } end
    end
    geo.panelIndex = indexPanels(geo.panels)
    for _, wall in ipairs(data.walls) do geo.wallById[wall.id] = wall end

    ---@type IsoBox[][]
    local viewPanels = {}
    for _, view in ipairs(data.views) do
        ---@type IsoBox[]
        local boxes = {}
        for _, sid in ipairs(view.order) do
            local panel = geo.panelBoxes[sid]
            if panel then
                for _, box in ipairs(panel) do boxes[#boxes + 1] = box end
            end
        end
        viewPanels[#viewPanels + 1] = boxes
    end

    ---@param test IsoBox
    local function pressed(test)
        for _, support in ipairs(geo.supports) do
            if Occlusion.Intersect(test, support.box) then return true end
        end
        return Space.HitsPanel(geo, test)
    end

    ---@param test IsoBox
    local function seen(test)
        local cx, cz = (test[1] + test[4]) / 2, (test[3] + test[6]) / 2
        for _, cy in ipairs({ test[2], test[2] + Grid.SEEN_HEIGHT }) do
            for _, panels in ipairs(viewPanels) do
                local covered = false
                for _, b in ipairs(panels) do
                    if Occlusion.Covers(b, cx, cy, cz) and Occlusion.Relation({ test }, { b }, true) == -1 then
                        covered = true
                        break
                    end
                end
                if not covered then return true end
            end
        end
        return false
    end

    ---@param owner string
    ---@param y number
    ---@param x0 number
    ---@param z0 number
    ---@param x1 number
    ---@param z1 number
    local function add(owner, y, x0, z0, x1, z1)
        local size = Grid.SIZE
        for ix = math.ceil(x0 / size - 1e-6), math.floor(x1 / size + 1e-6) - 1 do
            local column = geo.cellAt[ix] or {}
            geo.cellAt[ix] = column
            for iz = math.ceil(z0 / size - 1e-6), math.floor(z1 / size + 1e-6) - 1 do
                if not column[iz] then
                    ---@type IsoBox
                    local test = { ix * size, y, iz * size, (ix + 1) * size, y + Grid.CELL_CLEAR, (iz + 1) * size }
                    if not pressed(test) then
                        if seen(test) then
                            local cell = { ix = ix, iz = iz, y = y, owner = owner }
                            column[iz] = cell
                            geo.cells[#geo.cells + 1] = cell
                            geo.byOwner[owner] = (geo.byOwner[owner] or 0) + 1
                        else
                            geo.hidden = geo.hidden + 1
                        end
                    end
                end
            end
        end
    end

    table.sort(tops, function(a, b)
        if a.panel.box[5] ~= b.panel.box[5] then return a.panel.box[5] > b.panel.box[5] end
        if a.supportIndex ~= b.supportIndex then return a.supportIndex < b.supportIndex end
        return a.boxIndex < b.boxIndex
    end)
    for _, top in ipairs(tops) do
        local b = top.panel.box
        add(top.panel.sid, b[5], b[1], b[3], b[4], b[6])
    end
    for _, rect in ipairs(data.yard) do add("ground", data.ground, rect[1], rect[2], rect[3], rect[4]) end
    return geo
end

return Space
