-- 单一 UI 根容器，独立 MainShell / GameShell / OverlayPanel 生命周期。
-- 页面、弹窗、小弹窗都是面板：没写 visible 的放在一个面板栈里（Open / Close / Top / Stack，见下面“面板栈”），
-- 写了 visible 的是常驻面板（HUD、引导、Toast）。
-- 业务约定：Attach(app,metrics) 的 app 可带 dirty 标记（为真时下一帧刷新全部可见页面）；
-- metrics(app) 返回 {w,h,vw,vh,map,capsule,background}；画面框为整屏高、水平居中的 w 宽一列，不处理安全区，
-- 需要让开刘海、摄像头或手势条的面板自行用 SafeArea 处理。
-- 宿主判定、面板路径与 Shell 组件由 Configure 注入，框架不引用任何业务模块。
local UI=require("urhox-libs/UI")
local Registry=require("sumeru.toolkit.uikit.PanelRegistry")
local Components=require("sumeru.toolkit.uikit.ComponentRegistry")
local PanelInstance=require("sumeru.toolkit.uikit.PanelInstance")
local Toast=require("sumeru.toolkit.uikit.toast.Toast")
local DebugPanel=require("sumeru.toolkit.uikit.debug.DebugPanel")
local Meta=require("sumeru.toolkit.metakit")
local SliceSeams=require("sumeru.toolkit.uikit.SliceSeams")
local ImageBudget=require("sumeru.toolkit.uikit.ImageBudget")
---@class SumeruUIKitConfig
---@field host fun(app:table):string
---@field allows fun(def:SumeruPanelDefinition,app:table):boolean
---@field panelRoot string
---@field componentRoot string?
---@field shellComponents table<string,string[]>
---@field toast SumeruToastConfig|false|nil 内置提示的皮肤与样式覆盖；false 关闭内置提示
---@field debug boolean|nil 内置零皮肤调试面板（默认开，false 关闭），见 uikit/debug/DebugPanel
---@field sliceSeams boolean|nil 九宫格接缝修正（默认开，false 不装）：切片绘制时局部关几何抗锯齿，见 SliceSeams
---@field imageBudget number|false|nil 图片显存预算 MB（默认 160，false 不装）：看过但已不在画面上的图超预算就释放，见 ImageBudget

---@class SumeruPanelStackEntry
---@field key string
---@field props table
---@field seq integer
---@field layer integer

---@class SumeruUIKit
---@field active_ SumeruPanelInstance[]
---@field arch SumeruArchitecture?
---@field panels_ table<string,SumeruPanelDefinition>
---@field order_ SumeruPanelDefinition[]
---@field config_ SumeruUIKitConfig
---@field registry_ SumeruPanelRegistry
---@field stack_ SumeruPanelStackEntry[] 面板栈，从底到顶就是画面顺序
---@field seq_ integer
---@field openRevision_ table<string,integer>
local Kit={}
Kit.Layers={Scene=0,HUD=10,Badge=15,PhasePage=20,Guide=30,Page=40,Popup=50,Toast=60}
-- 默认配置：始终使用 main 宿主、所有面板均允许、面板位于 ui/panels；Destroy 不清除配置。
Kit.config_={host=function() return "main" end,allows=function() return true end,panelRoot="ui/panels",componentRoot=nil,shellComponents={}}
-- 复制上下文，避免不同页面互相覆盖。
local function copy(source,target) for k,v in pairs(source or {}) do target[k]=v end;return target end
-- 初始化宿主状态；不影响业务模拟和存档。
local function reset()
 Kit.registry_=Registry.new(Kit.config_.panelRoot);Kit.panels_={};Kit.order_={};Kit.active_={};Kit.shells_={}
 Kit.stack_={};Kit.seq_=0;Kit.openRevision_={}
 Kit.structureDirty_=true;Kit.dataDirty_=true;Kit.metricsKey_=nil;Kit.app_=nil
 Kit.noticeList_={};Kit.noticeSeq_=0;Kit.noticeRevision_=0
 Kit.root_=nil;Kit.frame_=nil;Kit.host_=nil;Kit.metrics_=nil
end
-- 注入业务配置：host(app) 返回宿主 Shell 名，allows(def,app) 判断面板是否允许出现，
-- panelRoot 为面板约定根路径，componentRoot 为未登记组件的查找根路径，shellComponents 为各 Shell 预加载组件，
-- toast 为内置提示的底图、文字与样式覆盖（false 关闭），sliceSeams=false 不装九宫格接缝修正，imageBudget 为图片显存预算 MB（false 不装）。需在 RegisterPanel 之前调用，未传字段保持原值。
function Kit:Configure(opts)
 copy(opts,self.config_)
 self.registry_:SetRoot(self.config_.panelRoot)
 Components:SetRoot(self.config_.componentRoot)
 self:MarkStructureDirty()
end
-- 挂接 App 和自适应测量函数；内置提示未关闭时注册在 overlay 宿主的 Toast 层；默认装上九宫格接缝修正和图片显存预算。
function Kit:Attach(app,metrics)
 self.app_=app;self.metrics_=metrics
 if self.config_.sliceSeams~=false then SliceSeams.Install() end
 if self.config_.imageBudget~=false then ImageBudget.Install(self.config_.imageBudget --[[@as number?]]) end
 if self.config_.toast~=false and not self.panels_[Toast.KEY] then
  self:RegisterPanel(Toast.KEY,{shell="overlay",owner="global",layer=self.Layers.Toast,template=Toast.TEMPLATE,controller=Toast.CONTROLLER,
   visible=function(_,kit) return kit:HasNotice() end})
 end
 if self.config_.debug~=false and not self.panels_[DebugPanel.KEY] then
  self:RegisterPanel(DebugPanel.KEY,{shell="overlay",owner="global",layer=self.Layers.Popup+5,modal=true,
   template=DebugPanel.TEMPLATE,controller=DebugPanel.CONTROLLER})
 end
 self:MarkStructureDirty()
end
-- 打开/关闭框架内置零皮肤调试面板（严格校验 Meta.IsAdmin；关闭时当帧立即隐藏并解绑点击，消除同帧执行窗口）。
function Kit:OpenDebug()
 if self.config_.debug==false or not Meta.IsAdmin() then return false end
 return self:Open(DebugPanel.KEY)
end
function Kit:CloseDebug()
 local closed=self:Close(DebugPanel.KEY)
 for _,entry in ipairs(self.active_) do
  if entry.key==DebugPanel.KEY then entry:Hide("debug-close");break end
 end
 return closed
end
-- 显示一次性通用提示，并让 Toast 层自行管理生命周期；不传时长时按字数给。
-- 可以几条同时在：新的排在最下面，各自计时消失，满了先挤掉最早的；一样的字不另起一条，移到最下面重新计时。
-- color 可选：这一条的字色（如好消息绿、坏消息红），不传用皮肤字色。传空文字清掉全部。
function Kit:ShowNotice(text,duration,color)
 local message=tostring(text or "")
 local list=self.noticeList_
 for i=#list,1,-1 do if message=="" or list[i].text==message then table.remove(list,i) end end
 if message~="" then
  local seconds=math.max(.1,tonumber(duration) or Toast.Duration(message,Toast.Resolve(self.config_.toast).style))
  self.noticeSeq_=self.noticeSeq_+1
  list[#list+1]={seq=self.noticeSeq_,text=message,color=color,duration=seconds,time=seconds}
  while #list>Toast.MAX do table.remove(list,1) end
 end
 self.noticeRevision_=self.noticeRevision_+1
 self:MarkStructureDirty();self:MarkDataDirty()
end
-- 判断当前是否存在仍在显示的通用提示。
function Kit:HasNotice() return #self.noticeList_>0 end
-- 读取最新一条提示的文本，没有时返回空串。
function Kit:GetNotice()
 local last=self.noticeList_[#self.noticeList_]
 return last and last.text or ""
end
-- 读取还在显示的全部提示，最早的在前，供 Toast 控制器排版。
---@return {seq:integer,text:string,color:number[]?,duration:number,time:number}[]
function Kit:GetNotices() return self.noticeList_ end
-- 读取提示修订号：增删任何一条都会变，供 Toast 控制器重排和播放动画。
function Kit:GetNoticeRevision() return self.noticeRevision_ end
-- 注册 JSON 面板，禁止旧 native 战场路径。
function Kit:RegisterPanel(key,definition)
 local def=copy(definition,{key=key,index=#self.order_+1})
 assert(def.shell=="main" or def.shell=="game" or def.shell=="overlay" or def.shell=="context","Missing UI shell: "..key)
 assert(not def.native and not def.mount and not def.build,"Only JSON UI panels are allowed: "..key)
 def.layer=def.layer or self.Layers.Page
 self.panels_[key]=def;self.order_[#self.order_+1]=def;self.registry_:Register(key,def)
 table.sort(self.order_,function(a,b) if a.layer==b.layer then return a.index<b.index end;return a.layer<b.layer end)
 self:MarkStructureDirty()
end
-- ---------------------------------------------------------------------------
-- 面板栈：页面、弹窗、小弹窗都是面板，没写 visible 的都由这一份有序列表管理，从底到顶就是画面顺序。
--   打开：压到自己那一层的最上面；默认不关别的、底下的照样显示和刷新（被上面 modal 的根挡住点击）。
--         opts.close 决定先关谁："top" 换掉最上面那个、"all" 关全部、"layer" 关同层的、
--         {keys} / key 关这几个、function(entry) 自己挑；不传就直接叠上。
--   关掉：Close(key) 不管它在第几层都能关，上下的不动；不传 key 关最上面那个。
--   同一个 key 只有一份，再打开挪到最上面、换新参数、重建。参数表原样存，不复制。
-- 写了 visible 的是常驻面板（HUD、引导、Toast），按状态显示，不进栈。
-- 层（layer）是硬分档：同层里后开的盖在先开的上面，高层永远在低层上面。
-- ---------------------------------------------------------------------------
local function stacked(def) return def~=nil and not def.visible end
-- 把关闭条件统一成判断函数：层号、key、key 列表或函数。
local function matcher(filter)
 if filter==nil then return function() return true end end
 if type(filter)=="number" then return function(e) return e.layer==filter end end
 if type(filter)=="string" then return function(e) return e.key==filter end end
 if type(filter)=="table" then
  ---@type table<string,boolean>
 local set={};for _,k in ipairs(filter) do set[k]=true end
  return function(e) return set[e.key]==true end
 end
 return filter
end
function Kit:index_(key) for i=#self.stack_,1,-1 do if self.stack_[i].key==key then return i end end end
-- 打一行栈轨迹，方便溯源。
function Kit:trace_(verb,key)
 local names={};for i,e in ipairs(self.stack_) do names[i]=e.key end
 print("[UI] "..verb.." "..tostring(key).." => "..(#names>0 and table.concat(names," > ") or "-"))
end
function Kit:fire_(name,key,props) if self.arch and self.arch.events then self.arch.events:Fire(name,key,props) end end
-- 拿掉第 i 条并派发关闭事件。
function Kit:remove_(i)
 local e=table.remove(self.stack_,i)
 self:MarkStructureDirty();self:fire_("sumeru.ui.closed",e.key)
 return e
end
-- 从上往下关掉满足条件的条目，返回关了几个。
function Kit:closeWhere_(fn)
 local n=0
 for i=#self.stack_,1,-1 do local e=self.stack_[i];if e and fn(e) then self:remove_(i);n=n+1 end end
 return n
end
-- 打开面板：压到自己那一层的最上面；props 在 Show(ctx) 的 ctx.pageProps 和 Props(key) 里读到。
-- 没注册、是常驻面板或当前不允许时返回 false。
---@param opts {close:string|string[]|integer|fun(entry:table):boolean|nil}|nil
function Kit:Open(key,props,opts)
 local def=self.panels_[key]
 if not stacked(def) or not self.config_.allows(def,self.app_) then return false end
 local close=opts and opts.close
 if close=="top" then
  local top=self.stack_[#self.stack_];if top and top.key~=key then self:remove_(#self.stack_) end
 elseif close=="all" then self:closeWhere_(function(e) return e.key~=key end)
 elseif close=="layer" then self:closeWhere_(function(e) return e.key~=key and e.layer==def.layer end)
 elseif close~=nil and close~="none" then local m=matcher(close);self:closeWhere_(function(e) return e.key~=key and m(e) end) end
 local i=self:index_(key);if i then table.remove(self.stack_,i) end
 self.seq_=self.seq_+1
 local entry={key=key,props=props or {},seq=self.seq_,layer=def.layer}
 local at=#self.stack_+1
 while at>1 and self.stack_[at-1].layer>def.layer do at=at-1 end
 table.insert(self.stack_,at,entry)
 self.openRevision_[key]=(self.openRevision_[key] or 0)+1
 self:MarkStructureDirty();self:trace_("open",key)
 self:fire_("sumeru.ui.opened",key,entry.props)
 return true
end
-- 关掉这个面板（不管在第几层）；不传 key 关最上面那个。返回是否关掉了。
function Kit:Close(key)
 local i
 if key then i=self:index_(key) elseif #self.stack_>0 then i=#self.stack_ end
 if not i then return false end
 local e=self:remove_(i);self:trace_("close",e.key)
 return true
end
-- 关掉全部；filter 可以是层号、key、key 列表或 function(entry)，只关满足的。返回关了几个。
function Kit:CloseAll(filter)
 local n=self:closeWhere_(matcher(filter))
 if n>0 then self:trace_("close-all",n) end
 return n
end
-- 关掉 key 上面叠的全部，回到它；key 不在栈里时什么都不做。返回关了几个。
function Kit:CloseAbove(key)
 local i=self:index_(key);if not i then return 0 end
 local n=0
 for j=#self.stack_,i+1,-1 do self:remove_(j);n=n+1 end
 if n>0 then self:trace_("back-to",key) end
 return n
end
-- 开着就关，没开就开。
function Kit:Toggle(key,props,opts) if self:Has(key) then return self:Close(key) end;return self:Open(key,props,opts) end
-- 最上面那个的 key 和参数；传 layer 只看这一层。栈空时为 nil。
---@return string|nil,table|nil
function Kit:Top(layer)
 for i=#self.stack_,1,-1 do local e=self.stack_[i];if layer==nil or e.layer==layer then return e.key,e.props end end
 return nil,nil
end
-- 在不在栈里（不一定在最上面）。
function Kit:Has(key) return self:index_(key)~=nil end
-- 打开参数和打开序号（每打开一次加一）；不在栈里时返回空表和 0。
---@return table,integer
function Kit:Props(key) local i=self:index_(key);if i then local e=self.stack_[i];return e.props,e.seq end;return {},0 end
-- 栈里有几个；传 layer 只数这一层。
function Kit:Count(layer)
 if layer==nil then return #self.stack_ end
 local n=0;for _,e in ipairs(self.stack_) do if e.layer==layer then n=n+1 end end;return n
end
-- 整个栈的副本，从底到顶，供溯源和测试。
---@return {key:string,layer:integer,seq:integer,props:table}[]
function Kit:Stack()
 local out={};for i,e in ipairs(self.stack_) do out[i]={key=e.key,layer=e.layer,seq=e.seq,props=e.props} end;return out
end
-- 不再被 allows 允许的条目拿掉（阶段变了、宿主换了）。
function Kit:pruneStack_()
 for i=#self.stack_,1,-1 do
  local e=self.stack_[i];local def=self.panels_[e.key]
  if not def or not self.config_.allows(def,self.app_) then self:remove_(i);self:trace_("drop",e.key) end
 end
end
-- 顶层实例的画面层级：layer*100，栈上面板再加它在本层的位置。
function Kit:zOf_(def)
 local base=(def.layer or 0)*100
 if not stacked(def) then return base end
 local n=0
 for _,e in ipairs(self.stack_) do if e.layer==def.layer then n=n+1 end;if e.key==def.key then return base+n end end
 return base
end
-- 标记结构需要增量同步。
function Kit:MarkStructureDirty() self.structureDirty_=true end
-- 标记现有控件的数据需要刷新。
function Kit:MarkDataDirty() self.dataDirty_=true end
-- 刷新当前可见页面；隐藏缓存页面不会被旧数据重新绘制。
function Kit:RefreshVisiblePages() self:refresh_() end
-- 判断面板可见性：栈上面板在栈里就显示（被盖住的也显示），常驻面板看 visible。
function Kit:panelVisible_(def,app)
 if not self.config_.allows(def,app) then return false end
 if stacked(def) then return self:index_(def.key)~=nil end
 return def.visible(app,self)==true
end
-- 对外查询面板是否打开。
function Kit:IsOpen(key) local d=self.panels_[key];return d and self:panelVisible_(d,self.app_) or false end
-- 按层级挂载实际打开过的页面；缓存仅保存独立实例，不提前创建全部页面。
function Kit:desiredKeys_(app)
 local keys={};local cached={}
 for _,entry in ipairs(self.active_) do cached[entry.key]=entry end
 for _,def in ipairs(self.order_) do
  local entry=cached[def.key];local scope=def.scope and def.scope(app) or nil
  local keep=def.keepMounted and entry and entry.scope==scope and self.config_.allows(def,app)
  if keep or self:panelVisible_(def,app) then keys[#keys+1]=def.key end
 end
 return keys
end
-- 构造独立面板上下文；capsule 为宿主胶囊在画面内的位置（无胶囊时为 nil），供贴顶控件局部让位。
function Kit:context_(key,metrics,frame)
 return {app=self.app_,ui=self,panelKey=key,w=metrics.w,h=metrics.h,map=metrics.map,capsule=metrics.capsule,frame=frame,
  pageProps=(self:Props(key)),host=self.host_}
end
-- 隐藏时禁用命中，显示时恢复原始策略，避免透明宿主拦截下层点击。
function Kit:setEntryVisible_(entry,visible,reason)
 if visible then
  local revision=self.openRevision_[entry.key]
  local reopen=entry.revision~=revision
  entry.revision=revision
  entry:Show(entry.context.pageProps,reopen)
 else entry:Hide(reason or "hidden") end
end
-- 委托独立实例挂载和清理；框架不解释页面内容。
function Kit:mount_(key,descriptor,ctx)
 local entry=PanelInstance.new(key,descriptor,ctx)
 entry.revision=self.openRevision_[key];entry.scope=descriptor.scope and descriptor.scope(self.app_) or nil
 if descriptor.isShell or self:panelVisible_(descriptor,self.app_) then entry:Show() else entry:Mount() end
 return entry
end
-- 先解绑控制器和组件，再释放唯一拥有的 Widget 子树。
function Kit:destroyEntry_(entry,reason)
 entry:Destroy(reason)
end
-- 创建轻量基础容器；整个应用只调用一次 SetRoot，直至关闭应用。
function Kit:ensureRoot_(metrics)
 if self.root_ then return end
 self.root_=UI.Panel{width="100%",height="100%",pointerEvents="box-none",backgroundColor=metrics.background}
 self.frame_=UI.Panel{position="absolute",left=0,top=0,width=metrics.w,height=metrics.h,overflow="hidden",pointerEvents="box-none"}
 self.root_:AddChild(self.frame_);UI.SetRoot(self.root_,true)
end
-- 只建立当前业务 Shell 和独立 OverlayPanel；路径按面板根路径约定推导，预加载组件取自配置。
function Kit:mountShell_(name,metrics)
 local key=name=="overlay" and "overlay" or name
 local template,controller=self.registry_:Paths(key)
 local descriptor={template=template,controller=controller,layer=name=="overlay" and 100 or 0,isShell=true,components=self.config_.shellComponents[name] or {}}
 local entry=self:mount_(key,descriptor,self:context_(key,metrics,self.frame_))
 self.shells_[name]=entry
end
-- 获取游戏 HUD / 建造 / 工具层或主页面 / Overlay 容器。
function Kit:parentFor_(def)
 local shell=def.shell=="context" and self.host_ or def.shell
 local entry=assert(self.shells_[shell],"Inactive UI shell: "..shell)
 return entry.controller:GetMountPoint(def),shell
end
-- 调度独立实例的显隐；作用域变化释放旧对局的页面实例。
function Kit:reconcile_(metrics,keys,resized)
 local host=self.config_.host(self.app_)
 local desired={};for _,key in ipairs(keys) do desired[key]=true end
 for i=#self.active_,1,-1 do
  local entry=self.active_[i];local scope=entry.def.scope and entry.def.scope(self.app_) or nil
  local reopened=entry.revision~=self.openRevision_[entry.key]
  if not desired[entry.key] or entry.scope~=scope or (host~=self.host_ and entry.shell~="overlay") or (reopened and (not entry.def.keepMounted or entry.failed)) then
   self:destroyEntry_(entry,"page-change");table.remove(self.active_,i)
  end
 end
 if self.host_~=host then
  if self.host_ and self.shells_[self.host_] then self:destroyEntry_(self.shells_[self.host_],"shell-change");self.shells_[self.host_]=nil end
  self.host_=host;self:mountShell_(host,metrics)
 end
 if not self.shells_.overlay then self:mountShell_("overlay",metrics) end
 local size={w=metrics.w,h=metrics.h,map=metrics.map,capsule=metrics.capsule,host=self.host_}
 for _,name in ipairs({self.host_,"overlay"}) do local entry=self.shells_[name];entry:Resize(size) end
 local existing={};for _,entry in ipairs(self.active_) do existing[entry.key]=true end
 for _,key in ipairs(keys) do
  if not existing[key] then
   local def=self.registry_:Resolve(key);local frame,shell=self:parentFor_(def)
   local entry=self:mount_(key,def,self:context_(key,metrics,frame));entry.shell=shell;self.active_[#self.active_+1]=entry
  end
 end
 for _,entry in ipairs(self.active_) do
  entry.context.pageProps=(self:Props(entry.key))
  if resized then entry:Resize(size) end
  self:setEntryVisible_(entry,self:panelVisible_(entry.def,self.app_),"page-change")
  local z=self:zOf_(entry.def)
  if entry.root and entry.z~=z then entry.z=z;entry.root:SetZIndex(z) end
 end
 self.activeKeys_=keys;self.structureDirty_=false;self.dataDirty_=true
end
-- 刷新存活控制器，不创建节点。
function Kit:refresh_()
 for _,entry in ipairs(self.active_) do entry:Refresh() end
end
-- 推进当前宿主和面板视觉；同时推进 MetaKit / TelemetryKit 超时保护与调试权限有效期检查。
function Kit:Update(dt)
 Meta.Update(dt)
 if self:Has(DebugPanel.KEY) and not Meta.IsAdmin() then self:CloseDebug() end
 local notices=self.noticeList_
 if #notices>0 then
  local step,expired=math.max(0,dt or 0),false
  for i=#notices,1,-1 do
   local notice=notices[i]
   notice.time=notice.time-step
   if notice.time<=0 then table.remove(notices,i);expired=true end
  end
  if expired then
   self.noticeRevision_=self.noticeRevision_+1
   self:MarkStructureDirty();self:MarkDataDirty()
  end
 end
 for _,name in ipairs({self.host_,"overlay"}) do local e=self.shells_[name];if e then e:Update(dt) end end
 for _,e in ipairs(self.active_) do if e.visible then e:Update(dt) end end
end
-- 同步屏幕尺寸、业务宿主和可见面板，Overlay 变化不重建战场。
function Kit:Flush(app)
 if not self.app_ then return end
 self.app_=app or self.app_;self:ensureRoot_(self.metrics_(self.app_))
 self:pruneStack_()
 local m=self.metrics_(self.app_)
 local left=(m.vw-m.w)/2
 local signature=table.concat({m.vw,m.vh,m.w,m.h},":")
 local resized=signature~=self.metricsKey_
 if resized then self.frame_:SetStyle({left=left,top=0,width=m.w,height=m.h});self.metricsKey_=signature end
 local keys=self:desiredKeys_(self.app_);local key=table.concat(keys,"|")
 for _,entry in ipairs(self.active_) do
  if entry.def.scope and entry.scope~=entry.def.scope(self.app_) then self.structureDirty_=true;break end
 end
 if resized or self.structureDirty_ or self.key_~=key or self.host_~=self.config_.host(self.app_) then
  self:reconcile_(m,keys,resized);self.key_=key
 end
 if self.dataDirty_ or self.app_.dirty then self:refresh_();self.dataDirty_=false;self.app_.dirty=false end
end
-- 关闭所有页面及宿主，不残留输入、动态节点和动画。
function Kit:Destroy()
 for i=#self.active_,1,-1 do self:destroyEntry_(self.active_[i],"shutdown") end
 for _,name in ipairs({self.host_,"overlay"}) do local e=self.shells_[name];if e then self:destroyEntry_(e,"shutdown") end end
 if self.root_ then UI.SetRoot(nil,true) end
 reset()
end
reset()
return Kit
