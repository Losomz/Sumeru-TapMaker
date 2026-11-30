-- 激励视频的唯一入口：游戏只调 Show / ShowRewardVideo，结果从回调拿；怎么放交给建的时候选好的那一个策略。
-- 四个策略，同一个接口 new(sdk) / name / CanShow() / Show(placement,onResult)：
--   blocked   BlockedAd：这台设备看不了广告（TapTap PC 版），每次回一次失败
--   simulate  SimulateAd：测试环境，不放广告，当场按看完回成功
--   gamealgo  GameAlgoAd：交给 GameAlgo SDK 放，ad_view 由它报（TelemetryKit 初始化成功时）
--   platform  PlatformAd：直接调宿主 sdk:ShowRewardVideoAd，不报数
-- 只在 Select 里按这个顺序选一次（new 时调），之后每次请求都交给同一个，不再判断环境。所以要在 TelemetryKit.Init 之后建。
-- 两个放广告的方法：
--   Show：只管放、不判断。返回值原样交回，每次回调原样转出去；游戏自己定什么时候收场、发不发奖。
--   ShowRewardVideo：业务结算入口。只取第一次结果，回到游戏后最多等三秒。
local Env=require("sumeru.toolkit.envkit")
local Telemetry=require("sumeru.toolkit.telemetrykit")
local BlockedAd=require("sumeru.toolkit.adkit.BlockedAd")
local SimulateAd=require("sumeru.toolkit.adkit.SimulateAd")
local GameAlgoAd=require("sumeru.toolkit.adkit.GameAlgoAd")
local PlatformAd=require("sumeru.toolkit.adkit.PlatformAd")
local Request=require("sumeru.toolkit.adkit.AdRequest")

---@class SumeruAdStrategy
---@field name string blocked / simulate / gamealgo / platform
---@field CanShow fun(self:SumeruAdStrategy):boolean 现在能不能放
---@field Show fun(self:SumeruAdStrategy,placement:string?,onResult:fun(result:table?)?):any,string? 返回值原样，回调原样转出去

---@class SumeruAdKit
---@field sdk table?
---@field request SumeruAdRequest?
---@field clock (fun():integer)?
---@field simulate boolean? nil 表示选的时候按 EnvKit
---@field blocked boolean? nil 表示选的时候按 EnvKit
---@field strategy SumeruAdStrategy
local Kit={};Kit.__index=Kit
-- 设备看不了广告时回调的 msg。
Kit.BLOCKED=BlockedAd.MSG

---@param config {sdk:table?,simulate:boolean?,blocked:boolean?,clock:(fun():integer)?}?
---@return SumeruAdKit
function Kit.new(config)
 local self=setmetatable({},Kit);self:init(config);return self
end

-- sdk：宿主的 sdk 本身，别包埋点的壳（GameAlgo 模式下 SDK 调的是全局 sdk）。
-- blocked=true：这台设备看不了广告；不传按 EnvKit.IsPCRelease()。
-- simulate=true：不放广告直接按看完；不传按 EnvKit.Has("skipAds")。
-- blocked 排在 simulate 前面：老项目传了 simulate=Platform.IsDesktopPlatform()，到了 PC 正式版也照样拦下，不会白给奖励。
function Kit:init(config)
 if self.request then self.request:detach();self.request=nil end
 config=config or {};self.sdk=config.sdk;self.clock=config.clock
 if config.simulate~=nil then self.simulate=config.simulate==true end
 if config.blocked~=nil then self.blocked=config.blocked==true end
 self:Select()
end

-- 选策略：按顺序取第一个成立的。只有这里判断环境；中途改了环境（Env.Enable / Env.Override）要再调一次才换。
---@return string name
function Kit:Select()
 local blocked=self.blocked
 if blocked==nil then blocked=Env.IsPCRelease() end
 local simulate=self.simulate
 if simulate==nil then simulate=Env.Has("skipAds") end
 ---@type SumeruPlatformAd|SumeruBlockedAd|SumeruSimulateAd|SumeruGameAlgoAd
 local S=PlatformAd
 if blocked then S=BlockedAd
 elseif simulate then S=SimulateAd
 elseif Telemetry.AdsReady() then S=GameAlgoAd end
 self.strategy=S.new(self.sdk)
 print("[AdKit] 激励广告走 "..self.strategy.name)
 return self.strategy.name
end

---@return string
function Kit:Strategy() return self.strategy.name end
function Kit:IsBusy() return self.request~=nil end
function Kit:IsSimulate() return self.strategy.name=="simulate" end
function Kit:IsBlocked() return self.strategy.name=="blocked" end
function Kit:CanRequest() return not self:IsBusy() and self.strategy:CanShow() end

-- 只管放、不判断：交给选好的策略，返回值原样交回，每次回调原样转给 onResult。
-- 返回值只说受理没有，结果只看回调的 success：返回值不是 true 的，后面也可能来回调（包括成功）。
-- 一次请求可能来零次、一次、两次回调，Show 不收场、不去重、不管忙不忙，调用方自己定规矩。
-- placement：广告位 key（TelemetryKit.Init 的 ads 里登记的），gamealgo 用它找广告位 ID。
---@param placement string?
---@param onResult fun(result:table?)?
---@return any accepted 原样的返回值
---@return string? err 没放出来的原因
function Kit:Show(placement,onResult)
 return self.strategy:Show(placement,onResult)
end

-- onStart 和 done 拿到同一条记录，项目可在播放前把它加入存档，在结算后补上奖励与次数。
---@param done (fun(result:table, record:SumeruAdRecord))?
---@param placement string?
---@param onStart (fun(record:SumeruAdRecord))?
---@return boolean started
---@return string? reason
function Kit:ShowRewardVideo(done,placement,onStart)
 if self:IsBusy() then return false,"广告正在播放" end
 local request=Request.new(placement,self:Strategy(),self.clock,function(result,record)
  self.request=nil
  if done then done(result,record) end
 end)
 self.request=request
 if onStart then
  local ok,err=pcall(onStart,request.record)
  if not ok then request:detach();self.request=nil;error(err,0) end
 end
 return request:show(self,placement)
end

-- UrhoX 自动提供这些通知。其他宿主或测试可自行转发。
function Kit:OnVisibility(visible,source)
 if self.request then self.request:visibility(visible,source) end
end
function Kit:Update()
 if self.request then self.request:update() end
end

local reported=setmetatable({},{__mode="k"})

-- 确认面板参数。打开、取消及后台回执均不触发业务操作；只有确认按钮发送这次请求的快照。
---@param record SumeruAdRecord
---@param text string
---@param context {game_version:string?,placement_name:string?,scene:string?,game_day:integer?,summary:string?}?
function Kit:ErrorDialog(record,text,context)
 local r,c=record,context or {}
 local fields={
  request_id=r.requestId,placement=r.id,strategy=r.strategy,started_at=r.at,outcome=r.outcome,
  summary=c.summary or r.detail,game_version=c.game_version,placement_name=c.placement_name or r.id,
  scene=c.scene,game_day=c.game_day,sdk_return=r.ret,sdk_error=r.sdkError,callback_count=r.cbs,
  callback_ms=r.ms,callback_success=r.cbs==0 and "no_callback" or r.success,callback_message=r.msg,
  elapsed_ms=r.elapsedMs,after_resume_ms=r.resumeMs,resume_source=r.resumeSource,
  reward_granted=r.rewarded,quota_spent=r.spent,
 }
 local host=self.sdk
 local function send()
  if reported[r] then return end
  reported[r]=true
  local ok,accepted=pcall(function()
   return host:LogEvent("ad_error_feedback",fields,function(code,message)
    print(string.format("[AdKit] feedback %s code=%s msg=%s",r.requestId,Request.scalar(code),Request.scalar(message)))
   end)
  end)
  print(string.format("[AdKit] feedback %s %s=%s",r.requestId,ok and "accepted" or "error",Request.scalar(accepted)))
 end
 return {text=text,yes="发送反馈",no=false,onYes=send}
end

return Kit
