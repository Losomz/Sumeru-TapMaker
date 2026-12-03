-- 广告奖励统一入口（带免广规则 AdFree）：
--   等待、设备限制、失败提示、100 秒超时保底与埋点全部由 AdKit 统一处理；
--   这里只管免广进度与每日次数，并在 AdKit 给出发奖许可时调用业务的 grant()。
---@class SumeruAdReward
local AdReward = {}
AdReward.__index = AdReward

AdReward.TEXTS = {
    cap = "今天的广告次数用完了，明天再来",
    limit = "今天的次数用完了，明天再来",
    denied = "这份奖励已经失效了，本次没扣次数。",
    progress = "免广进度 %d/%d",
    qualified = "今日免广已解锁",
    passStarted = "连续 %d 天达标，免广 %d 天",
    freeToday = "今天已经免广了",
    freePass = "免广中，还剩 %d 天",
    claimed = "今日 %d/%d",
}

---@class SumeruAdRewardConfig
---@field ad SumeruAdKit
---@field rules SumeruAdFree
---@field state fun():table
---@field notice? fun(text:string,good:boolean?)
---@field save? fun()
---@field onStart? fun(placement:string?)
---@field onEnd? fun()
---@field onError? fun(dialog:table,record:SumeruAdRecord)
---@field texts? table<string,string>

---@param config SumeruAdRewardConfig
function AdReward.new(config)
    local self = setmetatable({}, AdReward)
    self.ad = assert(config.ad, "AdReward 需要 ad（AdKit 实例）")
    self.rules = assert(config.rules, "AdReward 需要 rules（AdFree 实例）")
    self.state = assert(config.state, "AdReward 需要 state（返回存档里免广状态表的函数）")
    self.notice = config.notice; self.save = config.save; self.onStart = config.onStart; self.onEnd = config.onEnd
    self.onError = config.onError
    self.texts = {}
    for k, v in pairs(AdReward.TEXTS) do self.texts[k] = v end
    for k, v in pairs(config.texts or {}) do self.texts[k] = v end
    return self
end

function AdReward:IsBusy() return self.ad:IsBusy() end
function AdReward:WaitInfo(texts) return self.ad:WaitInfo(texts) end
function AdReward:Cancel() return self.ad:Cancel() end
function AdReward:Status() return self.rules:Status(self.state()) end
function AdReward:IsFree() return self:Status().free end
function AdReward:Left(key) return self.rules:Left(self.state(), key) end

local function say(self, text, good) if text and self.notice then self.notice(text, good) end end
local function persist(self) if self.save then self.save() end end
local function join(a, b) if a and b then return a .. " · " .. b end return a or b end

function AdReward:ProgressText(out)
    local r, t = self.rules, self.texts
    if out.passStarted then return t.passStarted:format(r.streakDays, r.passDays) end
    if out.qualified then return t.qualified end
    if out.counted then return t.progress:format(out.todayViews, r.dailyTarget) end
    return nil
end

local function play(self, placement, state, key, grant)
    local day = state.todayKey
    return self.ad:ShowRewardVideo(function(_, record)
        if self.onEnd then self.onEnd() end
        local settled = self.ad:Settle(record, function()
            local allowed, why
            if self.state() == state then allowed, why = self.rules:Check(state, key) end
            if not allowed or state.todayKey ~= day then
                return false, self.texts[why] or self.texts.denied
            end
            local text
            if grant then
                local value = grant()
                if not value then return false, self.texts.denied end
                text = value
                self.rules:AddUse(state, key)
            end
            local out = record.outcome == "ok" and self.rules:RecordView(state) or nil
            if not out then self.rules:RecordFree(state) end
            persist(self)
            return true, join(text, out and self:ProgressText(out) or nil)
        end, { texts = self.texts })
        self.ad:Present(settled, { onDialog = self.onError, onNotice = self.notice })
    end, placement, function()
        if self.onStart then self.onStart(placement) end
    end)
end

---@param key string
---@param grant fun():string?
---@return boolean
function AdReward:Reward(key, grant)
    if self.ad:IsBusy() then return false end
    local state = self.state()
    local ok, why = self.rules:Check(state, key)
    if not ok then say(self, self.texts[why], false); return false end
    if self.rules:IsFree(state) then
        local text = grant()
        if not text then return false end
        self.rules:RecordFree(state); self.rules:AddUse(state, key)
        local s = self.rules:Status(state)
        say(self, join(text, self.texts.claimed:format(s.todayTotal, s.dailyCap)), true)
        persist(self)
        return true
    end
    return play(self, key, state, key, grant)
end

---@param placement string
---@return boolean
function AdReward:Watch(placement)
    if self.ad:IsBusy() then return false end
    local state = self.state(); local s = self.rules:Status(state)
    if s.pass then say(self, self.texts.freePass:format(s.passDaysLeft), false); return false end
    if s.qualifiedToday then say(self, self.texts.freeToday, false); return false end
    local ok, why = self.rules:Check(state, nil)
    if not ok then say(self, self.texts[why], false); return false end
    return play(self, placement, state, nil, nil)
end

return AdReward
