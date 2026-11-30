-- 广告奖励统一入口：业务按钮只管调用 Reward(key,grant) 发奖，不判断免广、也不自己计次。
-- 入口先查当天总上限和这个广告点的上限；免广时不播广告直接发奖，否则播激励视频，完整看完才发奖并推进免广进度。
-- 看不了广告的设备（电脑版）提示去手机上看；已经免广的照样直接领（免广状态跟存档走，手机上攒的电脑上也能用）。
-- 规则在 AdFree，播放在 AdKit；游戏只注入存档里的状态、提示、存档，以及播放前后的钩子（暂停等）。
-- 广告点 key 一路传给 AdKit，数据后台的 ad_view 由那里按 key 报（TelemetryKit 登记的广告位），游戏不用自己埋点。
---@class SumeruAdReward
local AdReward={};AdReward.__index=AdReward

-- 默认提示文案；游戏在 new 时用 texts 覆盖其中几条即可。带 %d 的参数顺序见每行注释。
AdReward.TEXTS={
 cap="今天的广告次数用完了，明天再来",
 limit="今天的次数用完了，明天再来",
 unavailable="糟糕，广告没能开播，本次没扣次数。",
 device="因设备限制，无法观看广告，\n请移步手机端", -- 电脑版（AdKit blocked）；按逗号换行，免得「手机端」被折开
 incomplete="广告没看完，本次没扣次数。",
 failed="糟糕，广告播放失败了，本次没扣次数。",
 timeout="糟糕，回到游戏三秒还没等到广告结果，本次没扣次数。",
 no_response="糟糕，广告一直没回应，本次没扣次数。",
 invalid="糟糕，广告结果没能读出来，本次没扣次数。",
 reward_error="糟糕，奖励入账出了岔子，本次没扣次数。",
 denied="这份奖励已经失效了，本次没扣次数。",
 progress="免广进度 %d/%d",              -- 当天已看、当天目标
 qualified="今日免广已解锁",
 passStarted="连续 %d 天达标，免广 %d 天",  -- 连续天数、免广天数
 freeToday="今天已经免广了",
 freePass="免广中，还剩 %d 天",           -- 剩余天数
 claimed="今日 %d/%d",                   -- 当天已领、当天总上限
}

---@class SumeruAdRewardConfig
---@field ad SumeruAdKit
---@field rules SumeruAdFree
---@field state fun():table
---@field notice? fun(text:string)
---@field save? fun()
---@field onStart? fun(placement:string?)
---@field onEnd? fun()
---@field onError? fun(dialog:table,record:SumeruAdRecord)
---@field texts? table<string,string>

---@param config SumeruAdRewardConfig
function AdReward.new(config)
 local self=setmetatable({},AdReward)
 self.ad=assert(config.ad,"AdReward 需要 ad（AdKit 实例）")
 self.rules=assert(config.rules,"AdReward 需要 rules（AdFree 实例）")
 self.state=assert(config.state,"AdReward 需要 state（返回存档里免广状态表的函数）")
 self.notice=config.notice;self.save=config.save;self.onStart=config.onStart;self.onEnd=config.onEnd
 self.onError=config.onError
 self.texts={}
 for k,v in pairs(AdReward.TEXTS) do self.texts[k]=v end
 for k,v in pairs(config.texts or {}) do self.texts[k]=v end
 return self
end

function AdReward:IsBusy() return self.ad:IsBusy() end
function AdReward:Status() return self.rules:Status(self.state()) end
function AdReward:IsFree() return self:Status().free end
-- 某个广告点今天还能领几次（已算上当天总上限）。
function AdReward:Left(key) return self.rules:Left(self.state(),key) end

local function say(self,text) if text and self.notice then self.notice(text) end end
local function persist(self) if self.save then self.save() end end
local function join(a,b) if a and b then return a.." · "..b end return a or b end

-- 看完一次广告后的进度提示：刚开启长期免广、刚看满、进度 +1 三选一；没推进进度时为 nil。
function AdReward:ProgressText(out)
 local r,t=self.rules,self.texts
 if out.passStarted then return t.passStarted:format(r.streakDays,r.passDays) end
 if out.qualified then return t.qualified end
 if out.counted then return t.progress:format(out.todayViews,r.dailyTarget) end
 return nil
end

-- 发起和回调之间可能换档、跨天、用尽额度，或者业务对象已经失效。
local function settleView(self,state,day,key,grant,record)
 local allowed,why
 if self.state()==state then allowed,why=self.rules:Check(state,key) end
 if not allowed or state.todayKey~=day then
  record.outcome,record.detail="denied",self.texts[why] or self.texts.denied
  return record.detail
 end
 local text
 if grant then
  local called,value=pcall(grant)
  if not called then
   record.outcome,record.detail="reward_error","奖励处理出错："..tostring(value)
   return self.texts.reward_error
  end
  if not value then
   record.outcome,record.detail="denied",self.texts.denied
   return record.detail
  end
  text=value
  self.rules:AddUse(state,key)
  record.rewarded=true
 end
 local out=self.rules:RecordView(state)
 record.spent=1
 persist(self)
 return join(text,self:ProgressText(out))
end

local function play(self,placement,state,key,grant)
 if self.ad:IsBlocked() then say(self,self.texts.device);return false end
 local day=state.todayKey
 return self.ad:ShowRewardVideo(function(result,record)
  if self.onEnd then self.onEnd() end
  local text
  if result.success==true then
   text=settleView(self,state,day,key,grant,record)
  elseif record.outcome=="rejected" then text=self.texts.unavailable
  else text=self.texts[record.outcome] or self.texts.failed end
  if self.onError and record.outcome~="ok" and record.outcome~="incomplete" and record.outcome~="denied" then
   self.onError(self.ad:ErrorDialog(record,text),record)
  else
   say(self,text)
  end
 end,placement,function()
  if self.onStart then self.onStart(placement) end
 end)
end

-- 广告奖励唯一入口。key 是广告点：按它限次，也是数据后台的广告位 key（交给 AdKit 报 ad_view，也交给 onStart）。
-- grant() 发奖并返回提示；返回 nil 表示奖励已失效，本次不扣总次数、点位次数，也不推进免广。
-- 返回 true 表示已经免广直领，或广告已经开始播放。
---@param key string
---@param grant fun():string?
---@return boolean
function AdReward:Reward(key,grant)
 if self.ad:IsBusy() then return false end
 local state=self.state()
 local ok,why=self.rules:Check(state,key)
 if not ok then say(self,self.texts[why]);return false end
 if self.rules:IsFree(state) then
  local text=grant()
  if not text then return false end
  self.rules:RecordFree(state);self.rules:AddUse(state,key)
  local s=self.rules:Status(state)
  say(self,join(text,self.texts.claimed:format(s.todayTotal,s.dailyCap)))
  persist(self)
  return true
 end
 return play(self,key,state,key,grant)
end

-- 只看广告推进免广进度、没有奖励（如公告栏的「看广告 · 免广进度 +1」）；已免广时不播。同样占当天总次数。
---@param placement string 数据后台的广告位名
---@return boolean
function AdReward:Watch(placement)
 if self.ad:IsBusy() then return false end
 local state=self.state();local s=self.rules:Status(state)
 if s.pass then say(self,self.texts.freePass:format(s.passDaysLeft));return false end
 if s.qualifiedToday then say(self,self.texts.freeToday);return false end
 local ok,why=self.rules:Check(state,nil)
 if not ok then say(self,self.texts[why]);return false end
 return play(self,placement,state,nil,nil)
end

return AdReward
