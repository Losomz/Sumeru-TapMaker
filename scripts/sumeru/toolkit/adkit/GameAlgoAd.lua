-- 广告策略 gamealgo：交给 GameAlgo SDK 放（TelemetryKit 初始化成功时选它）。SDK 调宿主、报 ad_view，返回值和回调原样交回。
-- 宿主返回 nil 时 SDK 交回 false；结果照样只看回调。
-- placement 是 TelemetryKit.Init 的 ads 里登记的 key；没登记这次回一次失败、返回 false，不改走宿主。
-- 由 AdKit:Select 选中；游戏别直接用，从 AdKit 进。
local Telemetry=require("sumeru.toolkit.telemetrykit")
---@class SumeruGameAlgoAd : SumeruAdStrategy
local S={};S.__index=S

---@return SumeruGameAlgoAd
function S.new() return setmetatable({name="gamealgo"},S) end
function S:CanShow() return Telemetry.AdsReady() end
---@param placement string?
---@param onResult fun(result:table?)?
---@return any accepted
---@return string? err
function S:Show(placement,onResult)
 local function emit(result) if onResult then onResult(result) end end
 if not Telemetry.AdId(placement) then
  print("[AdKit] 广告位没登记："..tostring(placement))
  emit({success=false,msg="广告位没登记"});return false,"广告位没登记："..tostring(placement)
 end
 return Telemetry.ShowRewardVideoAd(placement,emit)
end

return S
