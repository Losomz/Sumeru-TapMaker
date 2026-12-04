-- 朝向 0–3：bit1 绕中心转 180°，bit0 x/z 对调。方块、尺寸、台面上东西的偏移都按这个换。
local Orient = {}

---@param b IsoBox
---@param t integer
---@return IsoBox
function Orient.Box(b, t)
    local x0, y0, z0, x1, y1, z1 = table.unpack(b)
    if t >= 2 then
        x0, x1 = -x1, -x0
        z0, z1 = -z1, -z0
    end
    if t & 1 ~= 0 then
        x0, z0 = z0, x0
        x1, z1 = z1, x1
    end
    return { x0, y0, z0, x1, y1, z1 }
end

---@param boxes IsoBox[]
---@param t integer
---@return IsoBox[]
function Orient.Boxes(boxes, t)
    local out = {}
    for i, b in ipairs(boxes) do out[i] = Orient.Box(b, t) end
    return out
end

---@param w number
---@param d number
---@param t integer
---@return number, number
function Orient.Size(w, d, t)
    if t & 1 ~= 0 then return d, w end
    return w, d
end

---@param dx number
---@param dz number
---@param from integer
---@param to integer
---@return number, number
function Orient.Offset(dx, dz, from, to)
    local k = from ~ to
    if k & 2 ~= 0 then dx, dz = -dx, -dz end
    if k & 1 ~= 0 then dx, dz = dz, dx end
    return dx, dz
end

---@param turns integer[]
---@param t integer
---@return boolean
function Orient.Has(turns, t)
    for _, turn in ipairs(turns) do
        if turn == t then return true end
    end
    return false
end

---@param turns integer[]
---@param t integer
---@return integer[]
function Orient.After(turns, t)
    local out = {}
    for _, turn in ipairs(turns) do
        if turn ~= t then out[#out + 1] = turn end
    end
    table.sort(out, function(a, b)
        if (a > t) ~= (b > t) then return a > t end
        return a < b
    end)
    return out
end

---@param ct integer
---@param cturns integer[]
---@param from integer
---@param to integer
---@return integer
function Orient.Child(ct, cturns, from, to)
    local k = from ~ to
    local n = ct ~ k
    return Orient.Has(cturns, n) and n or ct ~ (k & 1)
end

---@param axis "x"|"z"
---@return integer
function Orient.WallTurn(axis)
    return axis == "x" and 0 or 1
end

return Orient
