-- 框架内置零皮肤调试面板（sumeru-debug）：不依赖项目图片与自定义控件，由 UIKit:Attach 自动注册。
-- 展示统一元数据（游戏名、包版本、存档版本、平台、账号 ID、权限来源、远程配置状态）与通用「刷新远程配置」，
-- 并预留 6 个动态扩展按钮槽（DebugPanel.AddAction），项目按需注册业务调试功能，无需手写 UI。
local Env=require("sumeru.toolkit.envkit")
local Meta=require("sumeru.toolkit.metakit")
local RedeemKit=require("sumeru.toolkit.redeemkit")

local DebugPanel={};DebugPanel.__index=DebugPanel
DebugPanel.KEY="sumeru-debug"
DebugPanel.TEMPLATE="sumeru/toolkit/uikit/debug/debug.ui.json"
DebugPanel.CONTROLLER="sumeru.toolkit.uikit.debug.DebugPanel"
DebugPanel.MAX_ACTIONS=6

local COLOR_TEXT={236,238,244,255}
local COLOR_GOLD={246,204,116,255}
local COLOR_MUTED={140,148,164,255}
local SRC_NAME={local_="本地白名单",remote="远程名单",dev="本地开发"}

local actions={}

-- 注册项目自定义调试按钮（最多 MAX_ACTIONS 个）；同 id 覆盖，超出上限拒绝注册并返回 false。
function DebugPanel.AddAction(id,label,fn)
 assert(type(id)=="string" and id~="" and type(fn)=="function","[DebugPanel] AddAction 需要 id 和回调")
 for _,a in ipairs(actions) do
  if a.id==id then a.label=tostring(label or id);a.fn=fn;return true end
 end
 if #actions>=DebugPanel.MAX_ACTIONS then
  print("[DebugPanel] 扩展按钮已达上限（"..DebugPanel.MAX_ACTIONS.." 个），忽略："..id)
  return false
 end
 actions[#actions+1]={id=id,label=tostring(label or id),fn=fn}
 return true
end

function DebugPanel.RemoveAction(id)
 for i=#actions,1,-1 do if actions[i].id==id then table.remove(actions,i) end end
end

function DebugPanel.ClearActions() actions={} end
function DebugPanel.Actions() return actions end

local function setText(label,text,color)
 text=tostring(text or "")
 if label.lastText_~=text then label:SetText(text);label.lastText_=text end
 if color and label.lastColor_~=color then label:SetStyle({fontColor=color});label.lastColor_=color end
end

local function onTap(widget,fn)
 if not widget or type(widget.props)~="table" then return end
 widget.props.onClick=fn and function(_,e)
  if e then e:StopPropagation() end
  fn()
 end or nil
end

function DebugPanel.new() return setmetatable({},DebugPanel) end

function DebugPanel:Init(ctx)
 self.ctx=ctx;self.ui=ctx.ui;self.app=ctx.app;self.shown_=false
 local j=ctx.json
 self.root=ctx.root;self.box=j:Find("sumeru-debug-box")
 self.closeBtn=j:Find("sumeru-debug-close")
 self.okBtn=j:Find("sumeru-debug-ok")
 self.refreshBtn=j:Find("sumeru-debug-refresh")
 self.refreshText=j:Find("sumeru-debug-refresh-text")
 self.ver=j:Find("sumeru-debug-ver")
 self.env=j:Find("sumeru-debug-env")
 self.uid=j:Find("sumeru-debug-uid")
 self.src=j:Find("sumeru-debug-src")
 self.remote=j:Find("sumeru-debug-remote")
 self.empty=j:Find("sumeru-debug-empty")
 self.rows={j:Find("sumeru-debug-row-1"),j:Find("sumeru-debug-row-2"),j:Find("sumeru-debug-row-3")}
 self.slots={}
 for i=1,DebugPanel.MAX_ACTIONS do
  self.slots[i]={box=j:Find("sumeru-debug-act-"..i),text=j:Find("sumeru-debug-act-"..i.."-text")}
 end
 onTap(self.root,function() end)
 onTap(self.box,function() end)
 self:Resize(ctx)
end

function DebugPanel:Resize(ctx)
 self.root:SetStyle({width=ctx.w,height=ctx.h})
 self.box:SetStyle({width=math.min(420,ctx.w-32),maxHeight=math.max(240,ctx.h-16)})
end

function DebugPanel:isActive_()
 return self.shown_==true and self.ui~=nil and self.ui:Has(DebugPanel.KEY) and Meta.IsAdmin()
end

function DebugPanel:close_()
 self.shown_=false
 if self.root then
  self.root:SetVisible(false)
  self.root:SetProp("pointerEvents","none")
 end
 onTap(self.closeBtn,nil);onTap(self.okBtn,nil);onTap(self.refreshBtn,nil)
 for _,s in ipairs(self.slots or {}) do onTap(s.box,nil) end
 if self.ui then self.ui:CloseDebug() end
end

function DebugPanel:Show()
 if not Meta.IsAdmin() then self:close_();return end
 self.shown_=true
 self.unsub_=Meta.OnChange(function() if self.shown_ and self.ui then self:Refresh() end end)
 onTap(self.closeBtn,function() self:close_() end)
 onTap(self.okBtn,function() self:close_() end)
 onTap(self.refreshBtn,function()
  if not self:isActive_() then self:close_();return end
  Meta.RefreshRemoteConfig(function(ok,err)
   if not self.ui then return end
   self.ui:ShowNotice(ok and "远程配置已刷新" or ("刷新失败："..tostring(err or "网络异常")),2.2)
   if self.shown_ then self:Refresh() end
  end)
  if self.shown_ then self:Refresh() end
 end)
 self:Refresh()
end

function DebugPanel:Hide()
 self.shown_=false
 if self.unsub_ then self.unsub_();self.unsub_=nil end
 onTap(self.closeBtn,nil);onTap(self.okBtn,nil);onTap(self.refreshBtn,nil)
 for _,s in ipairs(self.slots or {}) do onTap(s.box,nil) end
end

function DebugPanel:Destroy()
 self:Hide()
 self.ctx=nil;self.ui=nil;self.app=nil
end

function DebugPanel:Refresh()
 if not self.ui or not self.shown_ then return end
 local ok,src=Meta.AdminSource()
 if not ok or not self.ui:Has(DebugPanel.KEY) then self:close_();return end
 local name=Meta.name~="" and (Meta.name.." · ") or ""
 setText(self.ver,name..(Meta.version~="" and Meta.version or "-"))
 setText(self.env,"存档 v"..tostring(Meta.saveVersion or 1).." · "..tostring(Env.Platform() or "-"))
 local uid=RedeemKit.UserId()
 setText(self.uid,uid and tostring(uid) or "未登录",uid and COLOR_GOLD or COLOR_MUTED)
 local srcLabel=src=="local" and SRC_NAME.local_ or SRC_NAME[src] or tostring(src or "")
 setText(self.src,srcLabel)
 local sum=Meta.RemoteSummary()
 if Meta.remoteFetching then
  setText(self.remote,"刷新中…",COLOR_GOLD)
 elseif sum then
  local gate=(sum.debugEnabled and "总开" or "总关").."/"..(sum.redeemEnabled and "兑开" or "兑关")
  setText(self.remote,string.format("%s · 码 %d+%d · 号 %d/%d",gate,sum.pub,sum.priv,sum.usersOn,sum.users),COLOR_TEXT)
 else
  setText(self.remote,"未加载",COLOR_MUTED)
 end
 setText(self.refreshText,Meta.remoteFetching and "刷新中…" or "刷新远程配置")
 local shown=0
 for i,slot in ipairs(self.slots) do
  local act=actions[i]
  slot.box:SetVisible(act~=nil)
  if act then
   shown=shown+1
   setText(slot.text,act.label)
   onTap(slot.box,function()
    if not self:isActive_() then self:close_();return end
    local fine,err=pcall(act.fn,self.app,self)
    if not fine then
     print("[DebugPanel] 动作 "..act.id.." 出错："..tostring(err))
     if self.ui then self.ui:ShowNotice("执行出错："..tostring(err),2.5) end
    end
    if self.shown_ then self:Refresh() end
   end)
  else
   onTap(slot.box,nil)
  end
 end
 for r,row in ipairs(self.rows) do
  if row then row:SetVisible(actions[(r-1)*2+1]~=nil or actions[(r-1)*2+2]~=nil) end
 end
 self.empty:SetVisible(shown==0)
end

return DebugPanel
