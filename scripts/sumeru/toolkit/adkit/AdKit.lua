-- 激励视频统一入口：
--   框架内部全权处理等待过程、设备不支持、提前关闭、播放失败、主动取消、100 秒超时保底（每日 3 次）以及弹窗/提示/埋点。
--   业务层完全不感知任何中间状态或错误分类，只管在框架给出 true 时执行发奖逻辑。
local Env = require("sumeru.toolkit.envkit")
local Telemetry = require("sumeru.toolkit.telemetrykit")
local BlockedAd = require("sumeru.toolkit.adkit.BlockedAd")
local SimulateAd = require("sumeru.toolkit.adkit.SimulateAd")
local GameAlgoAd = require("sumeru.toolkit.adkit.GameAlgoAd")
local PlatformAd = require("sumeru.toolkit.adkit.PlatformAd")
local Request = require("sumeru.toolkit.adkit.AdRequest")

---@class SumeruAdStrategy
---@field name string blocked / simulate / gamealgo / platform
---@field CanShow fun(self:SumeruAdStrategy):boolean
---@field Show fun(self:SumeruAdStrategy,placement:string?,onResult:fun(result:table?)?):any,string?

---@class SumeruAdAidState
---@field date string 自然日 YYYY-MM-DD
---@field used integer 当日已用保底次数

---@class SumeruAdSettleResult
---@field granted boolean 业务唯一依据：true 发奖，false 不发奖
---@field rewardMsg string? 业务发奖函数返回的提示语
---@field after fun()? 业务发奖函数返回的后置动作
---@field dialog table? 框架生成的弹窗参数（由 Present 自动展示）
---@field record SumeruAdRecord

---@class SumeruAdKitConfig
---@field sdk table?
---@field simulate boolean?
---@field blocked boolean?
---@field clock (fun():integer)?
---@field timeoutMs integer? 默认 100000（100 秒）
---@field aidDaily integer? 默认每天 3 次保底
---@field aidState (fun():SumeruAdAidState?)? 持久化保底状态表
---@field onWait (fun(view:table?))? 框架自动开关/刷新等待遮罩（传 nil 表示关闭）
---@field onDialog (fun(dialog:table, record:SumeruAdRecord))? 框架自动弹出提示框
---@field onNotice (fun(text:string, good:boolean?))? 框架自动弹出轻提示（Toast）
---@field texts table<string,string>? 可选覆盖提示语

---@class SumeruAdKit
---@field sdk table?
---@field request SumeruAdRequest?
---@field clock (fun():integer)?
---@field timeoutMs integer
---@field aidDaily integer
---@field aidState (fun():SumeruAdAidState?)?
---@field localAid SumeruAdAidState
---@field onWait (fun(view:table?))?
---@field onDialog (fun(dialog:table, record:SumeruAdRecord))?
---@field onNotice (fun(text:string, good:boolean?))?
---@field texts table<string,string>
---@field waitKey string?
---@field simulate boolean?
---@field blocked boolean?
---@field strategy SumeruAdStrategy
local Kit = {}
Kit.__index = Kit

Kit.BLOCKED = BlockedAd.MSG
Kit.DEFAULT_TIMEOUT_MS = Request.DEFAULT_TIMEOUT_MS
Kit.DEFAULT_AID_DAILY = 3
Kit.WAIT_TEXTS = Request.WAIT_TEXTS

Kit.TEXTS = {
    aidGranted = "这次未收到广告结果\n已为你保底结算，奖励照发\n今日保底剩余 %d/%d 次",
    aidExhausted = "这次未收到广告结果\n今日 %d 次保底已用完，本次不扣次数",
    aidDenied = "这次未收到广告结果\n%s",
    rejected = "广告未能开始播放，本次未扣次数",
    fail = "广告播放失败，本次未扣次数",
    device = "因设备限制，无法观看广告，\n请移步手机端",
    unsupported = "当前平台不支持播放广告，本次未扣次数",
    invalid = "广告结果异常，本次未扣次数",
    incomplete = "广告没看完，这次机会还在。",
    cancelled = "不等了，次数未扣，可重新看。",
    rewardError = "奖励处理出错，本次未扣次数",
    okButton = "知道了",
}

local function wallClock()
    if Time then return math.floor(Time:GetTimeSinceEpochMs()) end
    return os.time() * 1000
end

---@param config SumeruAdKitConfig?
---@return SumeruAdKit
function Kit.new(config)
    local self = setmetatable({}, Kit)
    self:init(config)
    return self
end

function Kit:init(config)
    self:Detach()
    config = config or {}
    self.sdk = config.sdk
    self.clock = config.clock
    self.timeoutMs = config.timeoutMs or Kit.DEFAULT_TIMEOUT_MS
    self.aidDaily = config.aidDaily ~= nil and math.max(0, math.floor(config.aidDaily)) or Kit.DEFAULT_AID_DAILY
    self.aidState = config.aidState
    self.localAid = { date = "", used = 0 }
    self.onWait = config.onWait
    self.onDialog = config.onDialog
    self.onNotice = config.onNotice
    self.texts = setmetatable({}, { __index = Kit.TEXTS })
    for k, v in pairs(config.texts or {}) do self.texts[k] = v end
    if config.simulate ~= nil then self.simulate = config.simulate == true end
    if config.blocked ~= nil then self.blocked = config.blocked == true end
    self:Select()
end

---@return integer
function Kit:Now()
    if self.clock then return self.clock() end
    return wallClock()
end

---@return string name
function Kit:Select()
    local blocked = self.blocked
    if blocked == nil then blocked = Env.IsPCRelease() end
    local simulate = self.simulate
    if simulate == nil then simulate = Env.Has("skipAds") end
    ---@type SumeruPlatformAd|SumeruBlockedAd|SumeruSimulateAd|SumeruGameAlgoAd
    local S = PlatformAd
    if blocked then S = BlockedAd
    elseif simulate then S = SimulateAd
    elseif Telemetry.AdsReady() then S = GameAlgoAd end
    self.strategy = S.new(self.sdk)
    print("[AdKit] 激励广告走 " .. self.strategy.name)
    return self.strategy.name
end

---@return string
function Kit:Strategy() return self.strategy.name end
function Kit:IsBusy() return self.request ~= nil end
function Kit:IsSimulate() return self.strategy.name == "simulate" end
function Kit:IsBlocked() return self.strategy.name == "blocked" end
function Kit:CanRequest() return not self:IsBusy() and self.strategy:CanShow() end

--- 今日还剩几次超时保底（按真实自然日计算）。
---@param ms integer?
---@return integer left
---@return string date
function Kit:AidLeft(ms)
    local t = ms or self:Now()
    local date = tostring(os.date("%Y-%m-%d", t // 1000))
    local st = self.aidState and self.aidState() or self.localAid
    local used = (st and st.date == date) and (st.used or 0) or 0
    return math.max(0, self.aidDaily - used), date
end

--- 消耗一次今日超时保底额度。
---@param ms integer?
function Kit:SpendAid(ms)
    local left, date = self:AidLeft(ms)
    local nextUsed = self.aidDaily - left + 1
    local st = self.aidState and self.aidState() or self.localAid
    if st then
        st.date = date
        st.used = nextUsed
    end
end

--- 框架自动驱动等待遮罩刷新（传入额外单行文本如“正在保存”时展示该文本；无活动请求时自动关闭）。
---@param customText string?
function Kit:RefreshWait(customText)
    if not self.onWait then return end
    if customText then
        local key = "custom|" .. customText
        if self.waitKey == key then return end
        self.waitKey = key
        self.onWait({ text = customText })
        return
    end
    local info = self:WaitInfo()
    if not info then
        self:CloseWait()
        return
    end
    local view = {
        title = info.title, body = info.body, text = info.clock,
        action = info.cancel, hint = info.hint,
        onAction = function() self:Cancel() end,
    }
    local key = table.concat({ view.body or "", view.text or "", view.action or "" }, "|")
    if self.waitKey == key then return end
    self.waitKey = key
    self.onWait(view)
end

function Kit:CloseWait()
    if self.waitKey ~= nil then
        self.waitKey = nil
        if self.onWait then self.onWait(nil) end
    end
end

--- 底层原样播放接口（不做超时和去重）。
---@param placement string?
---@param onResult fun(result:table?)?
---@return any accepted
---@return string? err
function Kit:Show(placement, onResult)
    return self.strategy:Show(placement, onResult)
end

--- 发起一次统一等待请求（默认等 timeoutMs=100 秒）。
---@param done (fun(result:table, record:SumeruAdRecord))?
---@param placement string?
---@param onStart (fun(record:SumeruAdRecord, request:SumeruAdRequest))?
---@param opts SumeruAdRequestOpts?
---@return boolean started
---@return string? reason
function Kit:ShowRewardVideo(done, placement, onStart, opts)
    if self:IsBusy() then return false, "广告正在播放" end
    opts = opts or {}
    if opts.timeoutMs == nil then opts.timeoutMs = self.timeoutMs end
    local request
    request = Request.new(placement, self:Strategy(), function() return self:Now() end, function(result, record)
        if self.request == request then self.request = nil end
        if done then done(result, record) end
    end, opts)
    self.request = request
    if onStart then
        local ok, err = pcall(onStart, request.record, request)
        if not ok then
            request:detach()
            if self.request == request then self.request = nil end
            self:CloseWait()
            error(err, 0)
        end
    end
    self:RefreshWait()
    if opts.cold then
        local ok = request:resume()
        if self.request == request then self:RefreshWait() end
        return ok
    end
    local started = request:show(self, placement)
    if self.request == request then self:RefreshWait() end
    return started
end

--- 冷启动接回一条尚未结算的广告请求（沿用原 startedMs 与 deadlineMs，不重调宿主 Show）。
---@param record SumeruAdRecord
---@param startedMs integer
---@param deadlineMs integer
---@param done fun(result:table, record:SumeruAdRecord)
---@return boolean
function Kit:ResumeRewardVideo(record, startedMs, deadlineMs, done)
    self:Detach()
    return self:ShowRewardVideo(done, record.id, nil, {
        record = record, startedMs = startedMs, deadlineMs = deadlineMs, cold = true,
    })
end

--- 当前等待请求给玩家看的提示信息（自动带上今日剩余保底次数）。
---@param texts table<string,string>?
---@return SumeruAdWait?
function Kit:WaitInfo(texts)
    if not self.request then return nil end
    return self.request:WaitInfo(texts, self:AidLeft())
end

--- 玩家点击“不等了”取消当前等待。
---@return boolean
function Kit:Cancel()
    if not self.request then return false end
    return self.request:cancel()
end

function Kit:Detach()
    if self.request then
        self.request:detach()
        self.request = nil
    end
    self:CloseWait()
end

function Kit:OnVisibility(visible, source)
    if self.request then self.request:visibility(visible, source) end
end

function Kit:Update()
    if self.request then
        self.request:update()
        if self.request then self:RefreshWait() end
    end
end

local reported = setmetatable({}, { __mode = "k" })

local function buildTapDbFields(r, c)
    c = c or {}
    return {
        request_id = r.requestId, placement = r.id, strategy = r.strategy, started_at = r.at, outcome = r.outcome,
        summary = c.summary or r.detail, game_version = c.game_version, placement_name = c.placement_name or r.id,
        scene = c.scene, game_day = c.game_day, sdk_return = r.ret, sdk_error = r.sdkError, callback_count = r.cbs,
        callback_ms = r.ms, callback_success = r.cbs == 0 and "no_callback" or r.success, callback_message = r.msg,
        elapsed_ms = r.elapsedMs, after_resume_ms = r.resumeMs, resume_source = r.resumeSource,
        reward_granted = r.rewarded == true or r.assisted == true, is_fallback = r.assisted == true, quota_spent = r.spent,
    }
end

function Kit:sendTapDb(r, context)
    if reported[r] then return false end
    reported[r] = true
    local host = self.sdk
    if not host or type(host.LogEvent) ~= "function" then return false end
    local fields = buildTapDbFields(r, context)
    local ok, accepted = pcall(function()
        return host:LogEvent("ad_error_feedback", fields, function(code, message)
            print(string.format("[AdKit] feedback %s code=%s msg=%s", r.requestId, Request.scalar(code), Request.scalar(message)))
        end)
    end)
    print(string.format("[AdKit] feedback %s %s=%s", r.requestId, ok and "accepted" or "error", Request.scalar(accepted)))
    return ok and accepted == true
end

function Kit:ReportDiagnostic(r, issueOutcome, granted, aidLeft, context)
    Telemetry.AdIssue({
        placement = r.id,
        outcome = issueOutcome,
        granted = granted,
        aid_left = aidLeft,
        elapsed_ms = r.elapsedMs,
        ret = r.ret,
        msg = r.msg ~= "" and r.msg or r.detail,
    })
    self:sendTapDb(r, context)
end

---@param record SumeruAdRecord
---@param text string
---@param context table?
function Kit:ErrorDialog(record, text, context)
    local function send() self:sendTapDb(record, context) end
    return { text = text, yes = self.texts.okButton, no = false, onYes = send }
end

--- 框架内部统一结算：处理全部结局（正常完播、100秒超时保底/用完、设备不支持、提前关、失败、未受理、取消）与自动埋点。
--- 业务只需提供一个无参 grantFn，框架只在应当发奖时调用它，最终对业务只返回布尔结果 granted。
---@param record SumeruAdRecord
---@param grantFn fun():boolean?,string?,(fun())?
---@param context {game_version:string?,placement_name:string?,scene:string?,game_day:integer?,texts:table<string,string>?}?
---@return SumeruAdSettleResult
function Kit:Settle(record, grantFn, context)
    local ms = self:Now()
    local r = record
    local T = setmetatable(context and context.texts or {}, { __index = self.texts })
    r.playbackOutcome = r.outcome
    local aidBefore = self:AidLeft(ms)
    local shouldTryGrant = (r.outcome == "ok") or (r.outcome == "timeout" and aidBefore > 0)

    local granted, rewardMsg, after, dialog = false, nil, nil, nil
    if shouldTryGrant then
        local called, ok, msg, post = pcall(grantFn)
        if not called then
            r.outcome = "reward_error"
            r.detail = T.rewardError .. "：" .. tostring(ok)
            dialog = self:ErrorDialog(r, T.rewardError, context)
        elseif ok == false or ok == nil then
            if r.outcome == "ok" then r.outcome = "denied" end
            r.detail = msg or "这单已经失效，次数未扣。"
            if r.playbackOutcome == "timeout" then
                dialog = self:ErrorDialog(r, string.format(T.aidDenied, r.detail), context)
            end
        else
            granted = true
            rewardMsg = type(ok) == "string" and msg == nil and ok or msg
            after = post
            r.spent = 1
            if r.outcome == "timeout" then
                self:SpendAid(ms)
                r.assisted = true
                local leftAfter = self:AidLeft(ms)
                r.detail = string.format(T.aidGranted, leftAfter, self.aidDaily)
                dialog = self:ErrorDialog(r, r.detail, context)
            else
                r.rewarded = true
                r.detail = rewardMsg or "奖励已到账。"
            end
        end
    else
        if r.outcome == "timeout" then
            r.detail = string.format(T.aidExhausted, self.aidDaily)
            dialog = self:ErrorDialog(r, r.detail, context)
        elseif r.outcome == "unsupported" then
            r.detail = r.msg == BlockedAd.MSG and T.device or T.unsupported
        elseif r.outcome == "incomplete" then
            r.detail = T.incomplete
        elseif r.outcome == "cancelled" then
            r.detail = T.cancelled
        elseif r.outcome == "rejected" then
            r.detail = T.rejected
            dialog = self:ErrorDialog(r, r.detail, context)
        elseif r.outcome == "invalid" then
            r.detail = T.invalid
            dialog = self:ErrorDialog(r, r.detail, context)
        else
            r.detail = T.fail
            dialog = self:ErrorDialog(r, r.detail, context)
        end
    end

    if r.outcome ~= "ok" and r.outcome ~= "incomplete" and r.outcome ~= "denied" and r.outcome ~= "unsupported" then
        local issueOutcome = r.outcome
        if r.playbackOutcome == "timeout" then
            if r.assisted then issueOutcome = "timeout_aid"
            elseif r.outcome == "reward_error" then issueOutcome = "reward_error"
            elseif aidBefore <= 0 then issueOutcome = "timeout_exhausted"
            else issueOutcome = "timeout_denied" end
        end
        self:ReportDiagnostic(r, issueOutcome, granted, self:AidLeft(ms), context)
    end

    return { granted = granted, rewardMsg = rewardMsg, after = after, dialog = dialog, record = r }
end

--- 框架统一展示结算结果：关掉等待遮罩，按结局弹提示框或轻提示。业务完全不用判断 dialog / toast / 错误种类。
---@param settled SumeruAdSettleResult
---@param handlers {onDialog:(fun(dialog:table,record:SumeruAdRecord))?,onNotice:(fun(text:string,good:boolean?))?}?
function Kit:Present(settled, handlers)
    self:CloseWait()
    local onDialog = (handlers and handlers.onDialog) or self.onDialog
    local onNotice = (handlers and handlers.onNotice) or self.onNotice
    local r = settled.record
    if settled.dialog and onDialog then
        if settled.granted and settled.rewardMsg and onNotice then
            onNotice(settled.rewardMsg, true)
        end
        onDialog(settled.dialog, r)
    elseif onNotice then
        local text = (settled.granted and settled.rewardMsg) or r.detail
        if text and text ~= "" then
            onNotice(text, settled.granted)
        end
    end
end

return Kit
