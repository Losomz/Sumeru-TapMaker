-- 广告策略 platform：直接调宿主 sdk:ShowRewardVideoAd（GameAlgo 没起来时选它）。返回值和回调原样交回，不报数。
-- 宿主没有广告接口时回一次失败、返回 false。
-- 由 AdKit:Select 选中；游戏别直接用，从 AdKit 进。
---@class SumeruPlatformAd : SumeruAdStrategy
---@field sdk table?
local S={};S.__index=S

---@param sdk table?
---@return SumeruPlatformAd
function S.new(sdk) return setmetatable({name="platform",sdk=sdk},S) end
function S:CanShow() return self.sdk~=nil and type(self.sdk.ShowRewardVideoAd)=="function" end
---@param _ string?
---@param onResult fun(result:table?)?
---@return any accepted
---@return string? err
function S:Show(_,onResult)
 local function emit(result) if onResult then onResult(result) end end
 if not self:CanShow() then emit({success=false,msg="当前平台不支持广告"});return false end
 local ok,accepted,err=pcall(function() return self.sdk:ShowRewardVideoAd(emit) end)
 if not ok then return false,"ShowRewardVideoAd 出错: "..tostring(accepted) end
 return accepted,err
end

return S
