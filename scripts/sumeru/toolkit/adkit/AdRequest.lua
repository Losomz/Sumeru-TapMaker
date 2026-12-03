-- 一次激励视频的统一等待请求。
-- 全部基于真实毫秒时间戳（非帧累加），默认等待 100 秒（可配置 timeoutMs），支持同步直回、异步等待、主动取消与跨进程恢复。
local Telemetry = require("sumeru.toolkit.telemetrykit")

---@class SumeruAdRequest
---@field record SumeruAdRecord
---@field now fun():integer
---@field start integer
---@field deadline integer
---@field cold boolean
---@field lateAt integer? 第一次发现已过截止的时刻（多半就是回到游戏那一下）
---@field node Node?
---@field events LuaScriptObject?
---@field result table?
---@field done (fun(result:table,record:SumeruAdRecord))?
local Request = {}
Request.__index = Request

Request.DEFAULT_TIMEOUT_MS = 100000
-- 等满 2 秒才露“不等了”：免得点广告按钮的连击误触，也给正常回调留出到达时间
Request.CANCEL_AFTER_MS = 2000
-- 过了截止才回到游戏（广告里点去了别的游戏、在别处待太久）：当场再等这么久，
-- 平台排着队的回调这时候到就照常结算，到不了才按超时（保底）收场。广告一定当场了结：
-- 收场后再来的回调一律不认，不补发（砍价、客人这类现场早就没了）。
Request.LATE_GRACE_MS = 2000

local UNSUPPORTED_MSGS = {
    ["device blocked"] = true,
    ["unsupported platform"] = true,
    ["当前平台不支持广告"] = true,
}

Request.WAIT_TEXTS = {
    title = "等待广告结果",
    why = "正在等广告平台回传，收到即发奖",
    ok = "",
    aid = "超时未收到将保底发奖（今日剩 %d 次）",
    none = "今日保底已用完，超时不扣次数",
    clock = "最多再等 %d 秒",
    cancel = "不等了",
    hint = "取消不扣次数，本次不发奖",
}

---@class SumeruAdRecord
---@field requestId string
---@field id string
---@field strategy string
---@field at integer Unix 秒
---@field ret string 宿主受理值
---@field sdkError string
---@field cbs integer 结算前收到的回调数（0 或 1）
---@field ms integer 首个回调距发起的毫秒数，未收到为 -1
---@field success string SDK 原始观看结果
---@field msg string SDK 原始消息
---@field outcome string pending / ok / incomplete / fail / invalid / rejected / timeout / cancelled / denied / reward_error
---@field playbackOutcome string? 原始播放结局
---@field detail string
---@field elapsedMs integer
---@field resumeMs integer 兼容保留字段，默认 -1
---@field resumeSource string
---@field rewarded boolean 正常完播发奖
---@field assisted boolean 超时保底发奖
---@field spent integer 实际占用点位次数（0 或 1）

local function wallClock()
    if Time then return math.floor(Time:GetTimeSinceEpochMs()) end
    return os.time() * 1000
end

-- 不展开宿主返回的对象，避免把整张表或 userdata 带进存档和埋点。
function Request.scalar(value)
    local kind = type(value)
    if kind == "nil" or kind == "boolean" or kind == "number" or kind == "string" then
        return tostring(value)
    end
    return "<" .. kind .. ">"
end

---@class SumeruAdRequestOpts
---@field timeoutMs integer? 等待超时毫秒数，默认 100000（100 秒）
---@field startedMs integer? 恢复已有请求时的起始毫秒时间戳
---@field deadlineMs integer? 恢复已有请求时的截止毫秒时间戳
---@field record SumeruAdRecord? 恢复已有请求时的记录表
---@field cold boolean? 是否为冷启动恢复的请求

---@param placement string?
---@param strategy string
---@param clock (fun():integer)?
---@param done fun(result:table,record:SumeruAdRecord)
---@param opts SumeruAdRequestOpts?
---@return SumeruAdRequest
function Request.new(placement, strategy, clock, done, opts)
    local now = clock or wallClock
    opts = opts or {}
    local start = opts.startedMs or now()
    local timeoutMs = opts.timeoutMs or Request.DEFAULT_TIMEOUT_MS
    local deadline = opts.deadlineMs or (start + timeoutMs)
    local record = opts.record
    if record then
        if opts.cold then record.resumeSource = "cold_start" end
    else
        record = {
            requestId = Telemetry.AttemptId("ad"), id = placement or "", strategy = strategy, at = start // 1000,
            ret = "", sdkError = "", cbs = 0, ms = -1, success = "", msg = "",
            outcome = "pending", playbackOutcome = "", detail = "", elapsedMs = -1, resumeMs = -1, resumeSource = "",
            rewarded = false, assisted = false, spent = 0,
        }
    end
    return setmetatable({
        record = record, now = now, start = start, deadline = deadline,
        cold = opts.cold == true, done = done,
    }, Request)
end

-- 使用独立的引擎事件接收对象，避免覆盖游戏全局 Update。
function Request:listen()
    if not Node or self.events then return end
    self.node = Node()
    local events = self.node:CreateScriptObject("LuaScriptObject")
    self.events = events
    events:SubscribeToEvent("Update", function() self:update() end)
end

function Request:detach()
    if self.events then
        self.events:UnsubscribeFromAllEvents()
        self.node:Remove()
        self.node, self.events = nil, nil
    end
    self.done = nil
end

function Request:deliver()
    local done, r = self.done, self.record
    if not done then return end
    self:detach()
    if r.outcome == "fail" and not self.cold and r.ret ~= "true" then
        r.outcome, r.detail = "rejected", "宿主未受理播放请求，并返回失败"
    end
    if r.outcome ~= "ok" then
        print(string.format("[AdKit] %s placement=%s strategy=%s outcome=%s ret=%s err=%s cb=%d msg=%s elapsedMs=%d",
            r.requestId, r.id, r.strategy, r.outcome, r.ret, r.sdkError, r.cbs, r.msg, r.elapsedMs))
    end
    done(self.result, r)
end

function Request:finish(outcome, detail, t, result)
    local r = self.record
    r.outcome, r.detail = outcome, detail
    r.elapsedMs = math.max(0, t - self.start)
    if result then
        -- 宿主可能复用同一张表派发多次同步回调，锁定首次回调的字段快照。
        local snapshot = {}
        for key, value in pairs(result) do snapshot[key] = value end
        self.result = snapshot
    else
        self.result = { success = false, msg = detail }
    end
    -- 同步回调先锁定结果，等 Show 返回写入受理值后再统一交付；冷启动恢复无 Show 调用，由调用处交付。
    if r.ret ~= "" or self.cold then self:deliver() end
end

-- 兼容旧调用方保留空实现；统一计时只认真实截止时间戳，不再猜前后台或停帧。
function Request:visibility(_, _) end

---@param t integer
---@return integer
function Request:leftMs(t)
    local stop = self.lateAt and (self.lateAt + Request.LATE_GRACE_MS) or self.deadline
    return math.max(0, stop - t)
end

---@param t integer
---@return boolean
function Request:checkDeadline(t)
    if t < self.deadline then return false end
    -- 冷启动接回的请求，旧进程的回调永远到不了，不用再等
    if not self.cold then
        self.lateAt = self.lateAt or t
        if t < self.lateAt + Request.LATE_GRACE_MS then return false end
    end
    self:finish("timeout", "等待广告结果超时", t)
    return true
end

function Request:update()
    if not self.done or self.result then return end
    self:checkDeadline(self.now())
end

---@class SumeruAdWait
---@field title string
---@field body string
---@field clock string
---@field cancel string?
---@field hint string
---@field waitedMs integer
---@field leftMs integer

---@param texts table<string,string>?
---@param aidLeft integer? 今日剩余保底次数（大于 0 时默认显示保底说明）
---@return SumeruAdWait?
function Request:WaitInfo(texts, aidLeft)
    if not self.done or self.result then return nil end
    local function T(key) return texts and texts[key] or Request.WAIT_TEXTS[key] end
    local t = self.now()
    local waited = math.max(0, t - self.start)
    local left = self:leftMs(t)
    local line1 = T("why")
    local fallbackLine
    if texts and texts.none ~= nil then
        fallbackLine = texts.none
    elseif type(aidLeft) == "number" and aidLeft > 0 then
        fallbackLine = string.format(T("aid"), aidLeft)
    else
        fallbackLine = T("none")
    end
    local line2 = T("ok") .. fallbackLine
    local body = (line1 ~= "" and line2 ~= "") and (line1 .. "\n" .. line2) or (line1 .. line2)
    return {
        title = T("title"),
        body = body,
        clock = string.format(T("clock"), math.ceil(left / 1000)),
        cancel = waited >= Request.CANCEL_AFTER_MS and T("cancel") or nil,
        hint = T("hint"),
        waitedMs = waited, leftMs = left,
    }
end

--- 玩家点“不等了”：当场按未完成收场（outcome=cancelled），之后再来的回调一律丢弃。
---@return boolean
function Request:cancel()
    if not self.done or self.result then return false end
    self:finish("cancelled", "玩家取消等待", self.now())
    if self.done then self:deliver() end
    return true
end

function Request:callback(result)
    if not self.done or self.result then return end
    local t = self.now()
    -- 过了截止、还在“当场”那 LATE_GRACE_MS 里到的回调照常算（checkDeadline 不收场）。
    -- 就算刚好落在截止帧收到明确的失败或提前关闭回调，也按真实失败/未看完算，绝不误判进超时保底。
    local explicitFalse = type(result) == "table" and result.success == false
    if not explicitFalse and self:checkDeadline(t) then return end
    local r, success = self.record, nil
    r.cbs, r.ms = 1, math.max(0, t - self.start)
    if type(result) == "table" then
        success = result.success
        r.msg = result.msg ~= nil and Request.scalar(result.msg) or ""
    else
        r.msg = "result=" .. Request.scalar(result)
    end
    r.success = Request.scalar(success)
    if type(success) ~= "boolean" then
        r.success = "invalid:" .. r.success
        self:finish("invalid", "回调缺少有效的布尔观看结果", t)
    elseif success then
        self:finish("ok", "广告已完整观看", t, result)
    elseif r.msg == "embed manual close" then
        self:finish("incomplete", "广告未完整观看", t, result)
    elseif UNSUPPORTED_MSGS[r.msg] then
        self:finish("unsupported", "当前设备或平台不支持广告", t, result)
    else
        self:finish("fail", "宿主返回广告失败", t, result)
    end
end

---@param ad SumeruAdKit
---@param placement string?
---@return boolean started
function Request:show(ad, placement)
    if not self.done then return false end
    self:listen()
    local called, accepted, err = pcall(ad.Show, ad, placement, function(result) self:callback(result) end)
    local r = self.record
    r.ret = called and Request.scalar(accepted) or "error"
    if called and accepted ~= nil and type(accepted) ~= "boolean" then
        r.ret = type(accepted) .. ":" .. r.ret
    end
    if not called then r.sdkError = Request.scalar(accepted)
    elseif err ~= nil then r.sdkError = Request.scalar(err) end
    local started = (called and accepted == true) or (self.result ~= nil and self.result.success == true)
    if self.done then
        if self.result then self:deliver()
        elseif not started then
            local detail = "宿主未受理播放请求"
            self:finish("rejected", detail, self.now(), { success = false, msg = r.sdkError ~= "" and r.sdkError or detail })
        end
    end
    return started
end

--- 冷启动恢复已有挂起请求：不重调宿主 Show，只继续监听截止时间或取消。
function Request:resume()
    if not self.done then return false end
    self:listen()
    self:update()
    return true
end

return Request
