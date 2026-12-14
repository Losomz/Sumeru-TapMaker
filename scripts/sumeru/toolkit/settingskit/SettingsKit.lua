-- 通用设置逻辑绑定器（无皮肤 Headless）：
-- 游戏自己画自己风格的 settings.ui.json，把常用控件交给 SettingsKit.Bind 即可复用全套通用逻辑：
--  1. title：管理员连点 5 次自动打开框架内置调试面板（ui:OpenDebug），普通玩家点击完全静默；
--  2. version：自动显示 Meta.VersionText()（普通「游戏名 · v1.0.35」/ 有权限「游戏名 · V1.0.35」）；
--  3. toggles：音频/震屏等布尔开关（反转、改开/关文字与颜色、回调保存）；
--  4. redeem：兑换码输入与提交防连点（「兑换中…」→ 成功后清空输入）；
--  5. cloud：CloudSync 状态文案与「同步/处理」按钮切换；
--  6. reset：清档确认按钮绑定。
local Meta=require("sumeru.toolkit.metakit")

local SettingsKit={};SettingsKit.__index=SettingsKit

local DEFAULT_ON={246,200,110,255}
local DEFAULT_OFF={150,132,118,255}
local DEFAULT_TEXT={244,227,189,255}
local DEFAULT_MUTED={150,132,118,255}
local DEFAULT_WARN={246,200,110,255}

local function setText(label,text,color)
 if not label then return end
 text=tostring(text or "")
 if label.lastText_~=text then label:SetText(text);label.lastText_=text end
 if color and label.lastColor_~=color then label:SetStyle({fontColor=color});label.lastColor_=color end
end

local function bindBtn(widget,fn,sfx,wrap)
 if not widget or type(widget.props)~="table" then return end
 if widget.SetDisabled then widget:SetDisabled(not fn) end
 widget.props.onClick=fn and function(_,e)
  if e then e:StopPropagation() end
  if sfx then sfx() end
  if wrap then wrap(fn) else fn() end
 end or nil
end

-- 创建绑定器。opts 全部按需传：
--  ui：UIKit 实例（用于 OpenDebug）
--  sfx：function() 按钮点击音效（可选）
--  wrap：function(fn) 点击包装器，如 app:Action（可选）
--  clock：测试用单调秒表（默认 os.clock）
--  title：标题点击区控件（管理员在 tapGap=3 秒总窗口内连点 taps=5 次自动打开内置调试面板）
--  version：底部版本号 Label（自动填 Meta.VersionText()）
--  toggles：{state=function() return p.settings end, items={{key="music",widget=btn},...}, on=color, off=color, onText="开", offText="关", onChange=function(key,val) end}
--  redeem：{input=tf, button=btn, submit=function(code,done) end, idleText="兑换", busyText="兑换中…"}
--  cloud：{label=lbl, button=btn, status=function() return sync:Status() end, onSync=function() end, colors={normal,muted,warn}}
--  reset：{button=btn, onReset=function() end}
function SettingsKit.Bind(opts)
 opts=opts or {}
 local self=setmetatable({},SettingsKit)
 self.opts=opts
 self.taps=opts.taps or 5
 self.tapGap=opts.tapGap or 3
 self.clock=opts.clock or os.clock
 self.tapCount=0
 self.tapStart=nil
 self.redeeming=false
 self.alive=true
 self:attach_()
 return self
end

function SettingsKit:clockNow_()
 local ok,t=pcall(self.clock)
 if ok and type(t)=="number" then return t end
 return os.clock()
end

function SettingsKit:run_(fn)
 if type(self.opts.wrap)=="function" then self.opts.wrap(fn) else fn() end
end

function SettingsKit:clickSfx_()
 if type(self.opts.sfx)=="function" then self.opts.sfx() end
end

-- 标题点击计数（也供自动化测试直接驱动）：整个手势（第 1 次到第 5 次）需在 tapGap 秒内完成。非管理员完全静默、不响应。
function SettingsKit:TapTitle()
 if not self.alive or not Meta.IsAdmin() then return false end
 local now=self:clockNow_()
 if not self.tapStart or (now-self.tapStart)>self.tapGap then
  self.tapCount=0
  self.tapStart=now
 end
 self.tapCount=self.tapCount+1
 if self.tapCount>=self.taps then
  self.tapCount=0;self.tapStart=nil
  if type(self.opts.onDebugOpen)=="function" then
   self.opts.onDebugOpen()
  elseif self.opts.ui and self.opts.ui.OpenDebug then
   self.opts.ui:OpenDebug()
  end
  return true
 end
 return false
end

function SettingsKit:submitRedeem_()
 local r=self.opts.redeem
 if not r or type(r.submit)~="function" or self.redeeming then return end
 self.redeeming=true
 if r.button then r.button:SetText(r.busyText or "兑换中…") end
 local submitted=r.input and r.input:GetValue() or ""
 local finished=false
 local function finish(ok)
  if finished then return end
  finished=true
  self.redeeming=false
  if not self.alive then return end
  if r.button then r.button:SetText(r.idleText or "兑换") end
  if ok and r.input and r.input:GetValue()==submitted then r.input:SetValue("") end
 end
 local callOk,err=pcall(r.submit,submitted,finish)
 if not callOk then
  print("[SettingsKit] 兑换提交出错："..tostring(err))
  finish(false)
 end
end

function SettingsKit:attach_()
 local o=self.opts
 local sfx=function() self:clickSfx_() end
 local wrap=function(fn) self:run_(fn) end
 if o.title and type(o.title.props)=="table" then
  -- 标题 5 连点不经过 0.15s 防连点锁，避免正常快速连点被吃掉；非管理员点击完全静默。
  o.title.props.onClick=function(_,e)
   if e then e:StopPropagation() end
   if not Meta.IsAdmin() then return end
   self:TapTitle()
  end
 end
 if o.toggles and o.toggles.items then
  local tg=o.toggles
  for _,it in ipairs(tg.items) do
   bindBtn(it.widget,function()
    if type(tg.state)~="function" then return end
    local st=tg.state()
    if type(st)~="table" then return end
    st[it.key]=not st[it.key]
    if tg.onChange then tg.onChange(it.key,st[it.key]) end
    self:Refresh()
   end,sfx,wrap)
  end
 end
 if o.redeem and o.redeem.button then
  self.redeeming=false
  o.redeem.button:SetText(o.redeem.idleText or "兑换")
  bindBtn(o.redeem.button,type(o.redeem.submit)=="function" and function() self:submitRedeem_() end or nil,sfx,wrap)
 end
 if o.cloud and o.cloud.button then
  bindBtn(o.cloud.button,o.cloud.onSync,sfx,wrap)
 end
 if o.reset and o.reset.button then
  bindBtn(o.reset.button,o.reset.onReset,sfx,wrap)
 end
 self.unsub_=Meta.OnChange(function() if self.alive then self:Refresh() end end)
 -- 每次打开设置页都强制重验正式服调试权限（即使 RemoteReady 退化为 false 也不保留旧授权缓存）。
 if Meta.remoteFile~="" then Meta.RefreshRemoteConfig(nil,{force=true,invalidateAuth=true}) end
 self:Refresh()
end

function SettingsKit:Refresh()
 if not self.alive then return end
 local o=self.opts
 if o.toggles and o.toggles.items then
  local tg=o.toggles
  local st=type(tg.state)=="function" and tg.state() or {}
  if type(st)~="table" then st={} end
  local onC,offC=tg.on or DEFAULT_ON,tg.off or DEFAULT_OFF
  local onT,offT=tg.onText or "开",tg.offText or "关"
  for _,it in ipairs(tg.items) do
   if it.widget then
    local on=st[it.key]==true
    it.widget:SetText(on and onT or offT)
    it.widget:SetStyle({fontColor=on and onC or offC})
   end
  end
 end
 if o.version then
  setText(o.version,Meta.VersionText(o.gameName))
 end
 if o.cloud and o.cloud.label and type(o.cloud.status)=="function" then
  local st=o.cloud.status() or {state="off"}
  local cols=o.cloud.colors or {}
  local normalC,mutedC,warnC=cols.normal or DEFAULT_TEXT,cols.muted or DEFAULT_MUTED,cols.warn or DEFAULT_WARN
  local text,color=nil,normalC
  if st.state=="off" then text,color="登录 TapTap 后自动同步",mutedC
  elseif st.state=="busy" then text="同步中…"
  elseif st.state=="error" then text,color="同步失败，稍后自动重试",warnC
  elseif st.state=="conflict" then text,color="云端有另一份存档",warnC
  elseif st.at then text="已同步 · "..os.date(os.date("%Y%m%d",st.at)==os.date("%Y%m%d") and "%H:%M" or "%m-%d %H:%M",st.at)
  else text,color="还没同步",mutedC end
  setText(o.cloud.label,text,color)
  if o.cloud.button then o.cloud.button:SetText(st.state=="conflict" and "处理" or "同步") end
 end
end

function SettingsKit:Unbind()
 self.alive=false
 if self.unsub_ then self.unsub_();self.unsub_=nil end
 local o=self.opts
 if o.title and type(o.title.props)=="table" then o.title.props.onClick=nil end
 if o.toggles and o.toggles.items then
  for _,it in ipairs(o.toggles.items) do
   if it.widget and type(it.widget.props)=="table" then it.widget.props.onClick=nil end
  end
 end
 if o.redeem and o.redeem.button and type(o.redeem.button.props)=="table" then o.redeem.button.props.onClick=nil end
 if o.cloud and o.cloud.button and type(o.cloud.button.props)=="table" then o.cloud.button.props.onClick=nil end
 if o.reset and o.reset.button and type(o.reset.button.props)=="table" then o.reset.button.props.onClick=nil end
end

return SettingsKit
