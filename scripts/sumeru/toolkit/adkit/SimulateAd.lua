-- 广告策略 simulate：测试环境不放广告，当场按完整观看回成功、返回 true，只为走通奖励链路。不报数。
-- 由 AdKit:Select 选中；游戏别直接用，从 AdKit 进。
---@class SumeruSimulateAd : SumeruAdStrategy
local S={};S.__index=S

---@return SumeruSimulateAd
function S.new() return setmetatable({name="simulate"},S) end
function S:CanShow() return true end
---@param _ string?
---@param onResult fun(result:table?)?
function S:Show(_,onResult)
 print("[AdKit] 测试环境跳过激励广告：按完整观看发放")
 if onResult then onResult({success=true,msg="local simulate"}) end
 return true
end

return S
