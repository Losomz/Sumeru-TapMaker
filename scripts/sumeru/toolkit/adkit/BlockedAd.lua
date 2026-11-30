-- 广告策略 blocked：这台设备看不了广告（TapTap PC 版）。不调宿主，每次请求回一次失败、返回 false。
-- 由 AdKit:Select 选中；游戏别直接用，从 AdKit 进。
---@class SumeruBlockedAd : SumeruAdStrategy
local S={};S.__index=S
-- 回调的 msg（AdKit.BLOCKED 就是它）。
S.MSG="device blocked"

---@return SumeruBlockedAd
function S.new() return setmetatable({name="blocked"},S) end
function S:CanShow() return false end
---@param _ string?
---@param onResult fun(result:table?)?
function S:Show(_,onResult)
 if onResult then onResult({success=false,msg=S.MSG}) end
 return false
end

return S
