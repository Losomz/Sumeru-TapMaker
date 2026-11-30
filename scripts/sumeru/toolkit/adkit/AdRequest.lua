-- 一次激励视频的生命周期。时间均为真实毫秒，只有当前请求的首个有效期内的回调可以结算。
local Telemetry = require("sumeru.toolkit.telemetrykit")
---@class SumeruAdRequest
---@field record SumeruAdRecord
---@field now fun():integer
---@field start integer
---@field lastFrame integer
---@field backAt integer?
---@field away boolean?
---@field lostFocus boolean?
---@field node Node?
---@field events LuaScriptObject?
---@field result table?
---@field done (fun(result:table,record:SumeruAdRecord))?
local Request = {}
Request.__index = Request

local RESUME_MS = 3000
local FOREGROUND_MS = 60000
local FRAME_GAP_MS = 5000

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
---@field outcome string pending / ok / incomplete / fail / invalid / rejected / timeout / no_response
---@field detail string
---@field elapsedMs integer
---@field resumeMs integer 距首次返回的毫秒数，未观察到返回为 -1
---@field resumeSource string
---@field rewarded boolean 由发奖方在入账后填写
---@field spent integer 由发奖方在计次后填写

local function wallClock()
    if Time then return math.floor(Time:GetTimeSinceEpochMs()) end
    return os.time() * 1000
end

-- 不展开宿主返回的对象，避免把整张表或 userdata 带进存档和反馈。
function Request.scalar(value)
    local kind = type(value)
    if kind == "nil" or kind == "boolean" or kind == "number" or kind == "string" then
        return tostring(value)
    end
    return "<" .. kind .. ">"
end

---@param placement string?
---@param strategy string
---@param clock (fun():integer)?
---@param done fun(result:table,record:SumeruAdRecord)
---@return SumeruAdRequest
function Request.new(placement, strategy, clock, done)
    local now = clock or wallClock
    local start = now()
    ---@type SumeruAdRecord
    local record = {
        requestId = Telemetry.AttemptId("ad"), id = placement or "", strategy = strategy, at = start // 1000,
        ret = "", sdkError = "", cbs = 0, ms = -1, success = "", msg = "",
        outcome = "pending", detail = "", elapsedMs = -1, resumeMs = -1, resumeSource = "",
        rewarded = false, spent = 0,
    }
    return setmetatable({ record = record, now = now, start = start, lastFrame = start, done = done }, Request)
end

-- 使用独立的引擎事件接收对象。订阅全局 Update 会覆盖游戏本身的帧回调。
function Request:listen()
    if not Node then return end -- 纯 Lua 宿主可以自行转发 Update / OnVisibility。
    self.node = Node()
    local events = self.node:CreateScriptObject("LuaScriptObject")
    self.events = events
    local function background() self:visibility(false, "background") end
    local function foreground() self:visibility(true, "foreground") end
    local function gameInput() self:visibility(true, "game_input") end
    events:SubscribeToEvent("AppWillEnterBackground", background)
    events:SubscribeToEvent("AppDidEnterBackground", background)
    events:SubscribeToEvent("AppWillEnterForeground", foreground)
    events:SubscribeToEvent("InputFocus", function(_, _, data)
        self:visibility(data:GetBool("Focus") and not data:GetBool("Minimized"), "focus")
    end)
    events:SubscribeToEvent("TouchBegin", gameInput)
    events:SubscribeToEvent("MouseButtonDown", gameInput)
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
    self:detach()
    if r.outcome == "fail" and r.ret ~= "true" then
        r.outcome, r.detail = "rejected", "宿主未受理播放请求，并返回失败"
    end
    if r.outcome ~= "ok" then
        print(string.format("[AdKit] %s placement=%s strategy=%s outcome=%s ret=%s err=%s cb=%d msg=%s elapsedMs=%d resumeMs=%d",
            r.requestId, r.id, r.strategy, r.outcome, r.ret, r.sdkError, r.cbs, r.msg, r.elapsedMs, r.resumeMs))
    end
    done(self.result, r)
end

function Request:finish(outcome, detail, t, result)
    local r = self.record
    r.outcome, r.detail = outcome, detail
    r.elapsedMs = math.max(0, t - self.start)
    if self.backAt then r.resumeMs = math.max(0, t - self.backAt) end
    if result then
        -- 宿主可能复用同一张表派发多次同步回调。交给业务的是第一次回调的字段。
        local snapshot = {}
        for key, value in pairs(result) do snapshot[key] = value end
        self.result = snapshot
    else
        self.result = { success = false, msg = detail }
    end
    -- 同步回调先锁定结果，等 Show 返回后再将原始受理值和结果一起交给业务。
    if r.ret ~= "" then self:deliver() end
end

function Request:returned(t, source)
    self.away = false
    if not self.backAt then self.backAt, self.record.resumeSource = t, source end
end

function Request:visibility(visible, source)
    if not self.done or self.result then return end
    if visible then
        if source ~= "game_input" or self.away then self:returned(self.now(), source) end
    else
        self.away = true
        if source == "focus" then self.lostFocus = true end
    end
end

-- 回调与帧更新都先检查同一个截止时间，边界帧中回调先到也不能延长期限。
function Request:checkDeadline(t)
    if not self.backAt then
        if self.away and input and not input:HasFocus() then
            self.lostFocus = true
        elseif self.away and self.lostFocus then
            self:returned(t, "focus_poll")
        elseif t - self.lastFrame >= FRAME_GAP_MS then
            self:returned(t, "frame_gap")
        end
    end
    if self.backAt then
        if t - self.backAt < RESUME_MS then return false end
        self:finish("timeout", "回到游戏满3秒，未收到广告结果", t)
    elseif not self.away and t - self.start >= FOREGROUND_MS then
        self:finish("no_response", "前台持续运行，宿主一直未返回广告结果", t)
    else
        return false
    end
    return true
end

function Request:update()
    if not self.done or self.result then return end
    local t = self.now()
    self:checkDeadline(t)
    self.lastFrame = t
end

function Request:callback(result)
    if not self.done or self.result then return end
    local t = self.now()
    if self:checkDeadline(t) then return end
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
    else
        self:finish("fail", "宿主返回广告失败", t, result)
    end
end

---@param ad SumeruAdKit
---@param placement string?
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

return Request
