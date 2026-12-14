-- 核心全局元数据 Model（注册名 "Meta"）：全项目单一事实来源。
-- 统一管理：游戏名、唯一包版本号（release.js / TelemetryKit / 设置页 / 调试面板共用）、存档版本号与存档名、
-- 项目本地管理员白名单、以及 GameAlgo 远程配置文件（redeem.json，同时托管动态兑换码和远程调试权限）。
local Env=require("sumeru.toolkit.envkit")
local RedeemKit=require("sumeru.toolkit.redeemkit")
local TelemetryKit=require("sumeru.toolkit.telemetrykit")
local SaveKit=require("sumeru.toolkit.savekit")
local CloudSync=require("sumeru.toolkit.savekit.CloudSync")

---@class SumeruMetaKit
local Meta={}

Meta.name=""
Meta.version=""
Meta.saveVersion=1
Meta.saveKey=""
Meta.cloudKey="save"
Meta.admins={}
Meta.remoteFile="redeem.json"
Meta.remoteTTL=60              -- 正式服调试权限远程配置有效期（秒）；超时需重新刷新核验
Meta.redeemFallbackTTL=300     -- 兑换现拉失败时本地缓存最长回退有效期（秒）
Meta.remoteTimeout=12          -- 单次远程配置文件拉取独立超时（秒）
Meta.remoteCfg=nil
Meta.remoteCfgAt=nil
Meta.remoteFetching=false

local fetchFn=nil
local getFn=nil
local readyFn=nil
local clockFn=nil
local listeners={}
local remoteSeq=0
local appliedSeq=0
local minAcceptedSeq=0
local maxVersion=nil
local hasLiveFetch=false
local lastSdkRaw=nil
local authInvalidated=false
local remoteCfgAge=0
local activeFetch=nil
local pendingRedeem={}
local pendingRedeemId=0

local function clockSec()
 if type(clockFn)=="function" then
  local ok,v=pcall(clockFn)
  if ok and type(v)=="number" then return v end
 end
 return os.clock()
end

local function notify()
 for fn in pairs(listeners) do pcall(fn) end
end

local function globalJson()
 local ok,v=pcall(function() return cjson end)
 return ok and v or nil
end

local function readCurrentSdkRaw_()
 local fn=type(getFn)=="function" and getFn or TelemetryKit.GetConfigFile
 local ok,raw=pcall(fn,Meta.remoteFile)
 if not ok or raw==nil or raw=="" then return nil end
 return raw
end

local function cfgVersion_(cfg)
 if type(cfg)~="table" then return nil end
 local v=tonumber(cfg.version)
 if type(v)=="number" and v==v and v~=math.huge and v~=-math.huge and math.floor(v)==v and v>0 then
  return math.floor(v)
 end
 return nil
end

local function isDebugClosed_(cfg)
 if type(cfg)~="table" then return false end
 if cfg.debug==nil then return false end
 if type(cfg.debug)~="table" then return true end
 if cfg.debug.enabled~=nil and type(cfg.debug.enabled)~="boolean" then return true end
 return cfg.debug.enabled==false
end

local function isRedeemClosed_(cfg)
 if type(cfg)~="table" then return false end
 if cfg.redeem~=nil then
  if type(cfg.redeem)~="table" then return true end
  if cfg.redeem.enabled~=nil and type(cfg.redeem.enabled)~="boolean" then return true end
  if cfg.redeem.enabled==false then return true end
 end
 if cfg.redeemEnabled~=nil then
  if type(cfg.redeemEnabled)~="boolean" then return true end
  if cfg.redeemEnabled==false then return true end
 end
 return false
end

local function isCacheExpired_(ttl)
 if not Meta.remoteCfg or Meta.remoteCfgAt==nil then return true end
 local delta=clockSec()-Meta.remoteCfgAt
 if delta<0 or delta>ttl then return true end
 if remoteCfgAge>ttl then return true end
 return false
end

local function cancelActiveFetch_(reason)
 local prev=activeFetch
 if not prev then return end
 activeFetch=nil
 Meta.remoteFetching=false
 if prev.onCancel then prev.onCancel(reason or "请求已取消") end
end

local function resetRemoteCache_(invalidateAuth,captureSdkRaw)
 cancelActiveFetch_("配置已重置")
 Meta.remoteCfg=nil
 Meta.remoteCfgAt=nil
 Meta.remoteFetching=false
 remoteCfgAge=0
 maxVersion=nil
 hasLiveFetch=false
 authInvalidated=invalidateAuth==true
 lastSdkRaw=captureSdkRaw and readCurrentSdkRaw_() or nil
 remoteSeq=remoteSeq+1
 appliedSeq=remoteSeq
 minAcceptedSeq=remoteSeq
 local list={}
 for id,item in pairs(pendingRedeem) do list[#list+1]=item;pendingRedeem[id]=nil end
 for _,item in ipairs(list) do item.onTimeout("config reset") end
end

-- 启动时声明一次（建议放在项目固定文件 scripts/game/config/AppMeta.lua，release.js 只改这一处 version）。
-- cfg：name、version、saveVersion、saveKey、cloudKey、admins（项目本地白名单，不要写进框架）、remoteFile、
--      remoteTTL、redeemFallbackTTL、remoteTimeout、clock、
--      fetchConfig(name,cb)、getConfig(name)、remoteReady()（不传时默认桥接 TelemetryKit）。
function Meta.Setup(cfg)
 cfg=cfg or {}
 local prevFile=Meta.remoteFile
 local prevFetch,prevGet,prevReady,prevClock=fetchFn,getFn,readyFn,clockFn
 if cfg.name~=nil then Meta.name=tostring(cfg.name) end
 if cfg.version~=nil then Meta.version=tostring(cfg.version) end
 if cfg.saveVersion~=nil then Meta.saveVersion=math.floor(tonumber(cfg.saveVersion) or 1) end
 if cfg.saveKey~=nil then Meta.saveKey=tostring(cfg.saveKey) end
 if cfg.cloudKey~=nil then Meta.cloudKey=tostring(cfg.cloudKey) end
 if cfg.admins~=nil then Meta.admins=cfg.admins end
 if cfg.remoteFile~=nil then Meta.remoteFile=tostring(cfg.remoteFile) end
 if cfg.remoteTTL~=nil then Meta.remoteTTL=math.max(1,tonumber(cfg.remoteTTL) or 60) end
 if cfg.redeemFallbackTTL~=nil then Meta.redeemFallbackTTL=math.max(1,tonumber(cfg.redeemFallbackTTL) or 300) end
 if cfg.remoteTimeout~=nil then Meta.remoteTimeout=math.max(1,tonumber(cfg.remoteTimeout) or 12) end
 clockFn=cfg.clock
 fetchFn=cfg.fetchConfig
 getFn=cfg.getConfig
 readyFn=cfg.remoteReady
 if cfg.clearCache==true or Meta.remoteFile~=prevFile or fetchFn~=prevFetch or getFn~=prevGet or readyFn~=prevReady or clockFn~=prevClock then
  resetRemoteCache_(false,false)
 end
 return Meta
end

-- 订阅元数据/远程配置变化（用于触发界面刷新）；返回取消函数。
function Meta.OnChange(fn)
 if type(fn)~="function" then return function() end end
 listeners[fn]=true
 return function() listeners[fn]=nil end
end

-- 玩家存档公共字段模板（混入 player 结构，redeemed 使用 SaveKit.map(false) 避免编解码丢失动态键）。
function Meta.PlayerSchema(opts)
 opts=opts or {}
 local base={
  settings={music=true,sfx=true,shake=true},
  redeemed=SaveKit.map(false),
 }
 for k,v in pairs(opts) do base[k]=v end
 return base
end

-- 通用标准存档片段：settings / redeemed 用于 player 结构（已用 SaveKit.map(false)），sync 位于存档根级（root.sync）。
function Meta.BaseSchema(opts)
 opts=opts or {}
 local base={
  settings={music=true,sfx=true,shake=true},
  redeemed=SaveKit.map(false),
  sync=CloudSync.Schema(),
 }
 for k,v in pairs(opts) do base[k]=v end
 return base
end

function Meta.RemoteReady()
 if type(readyFn)=="function" then
  local ok,v=pcall(readyFn)
  return ok and v==true
 end
 return TelemetryKit.Ready()
end

local function applyConfig_(raw,seq,silent)
 local cfg=RedeemKit.ParseRemote(raw,globalJson())
 if not cfg then return nil end
 local nv=cfgVersion_(cfg)
 if seq~=nil then
  if seq<appliedSeq or seq<minAcceptedSeq then return nil end
  if maxVersion~=nil and nv~=nil and nv<maxVersion then return nil end
  appliedSeq=seq
  if nv~=nil then maxVersion=math.max(maxVersion or 0,nv) end
 else
  remoteSeq=remoteSeq+1
  appliedSeq=remoteSeq
  minAcceptedSeq=remoteSeq
  maxVersion=nv
 end
 Meta.remoteCfg=cfg
 Meta.remoteCfgAt=clockSec()
 remoteCfgAge=0
 authInvalidated=false
 if type(raw)=="string" then lastSdkRaw=raw end
 if not silent then notify() end
 return cfg
end

-- 审慎吸收 SDK 预拉快照：无序快照绝不可降级版本、绝不可重开已关闭的调试/兑换总闸，
-- 在已发起过现拉、清缓存或重验中时绝不可重新授予调试权限；仅在冷启动未现拉时初始化，或在现拉失败时吸收更严格的关闸快照。
local function syncSdkSnapshot_(forRedeemFallback)
 local raw=readCurrentSdkRaw_()
 if raw==nil or raw==lastSdkRaw then return end
 lastSdkRaw=raw
 local cfg=RedeemKit.ParseRemote(raw,globalJson())
 if not cfg then return end
 local nv=cfgVersion_(cfg)
 if maxVersion~=nil and nv~=nil and nv<maxVersion then return end
 if Meta.remoteCfg==nil then
  if authInvalidated or hasLiveFetch then
   if forRedeemFallback and isRedeemClosed_(cfg) then
    Meta.remoteCfg=cfg
    Meta.remoteCfgAt=clockSec()
    remoteCfgAge=0
    if nv~=nil then maxVersion=math.max(maxVersion or 0,nv) end
   end
   return
  end
  Meta.remoteCfg=cfg
  Meta.remoteCfgAt=clockSec()
  remoteCfgAge=0
  if nv~=nil then maxVersion=math.max(maxVersion or 0,nv) end
  authInvalidated=false
  return
 end
 local cur=Meta.remoteCfg
 local curDbgClosed=isDebugClosed_(cur)
 local curRedClosed=isRedeemClosed_(cur)
 local newDbgClosed=isDebugClosed_(cfg)
 local newRedClosed=isRedeemClosed_(cfg)
 -- 绝不允许无序 SDK 快照把任何已关闭的总闸重新打开
 if (curDbgClosed and not newDbgClosed) or (curRedClosed and not newRedClosed) then return end
 local moreRestrictive=(newDbgClosed and not curDbgClosed) or (newRedClosed and not curRedClosed)
 if moreRestrictive then
  Meta.remoteCfg=cfg
  if nv~=nil then maxVersion=math.max(maxVersion or 0,nv) end
  if newDbgClosed then authInvalidated=true end
  return
 end
 -- 仅在从未发起过现拉、未处于重验中、且快照版本严格更新时才更新冷启动预拉缓存
 if not hasLiveFetch and not authInvalidated and nv~=nil and maxVersion~=nil and nv>maxVersion then
  Meta.remoteCfg=cfg
  Meta.remoteCfgAt=clockSec()
  remoteCfgAge=0
  maxVersion=nv
 end
end

-- 解析并缓存远程配置表（字符串按 JSON 解，表直接用）。
function Meta.SetRemoteConfig(raw)
 return applyConfig_(raw,nil,false)
end

-- 清除当前远程配置缓存并锁定旧 SDK 快照不再回流（自检或切号/撤权时调用）。
function Meta.ClearRemoteConfig()
 resetRemoteCache_(true,true)
 notify()
end

-- 检查并推进超时与权限有效期（由 UIKit:Update 自动每帧调用，无界面环境也可手动调用 Meta.Update(dt)）。
function Meta.CheckTimeout(dt)
 local step=math.max(0,tonumber(dt) or 0)
 TelemetryKit.Update(step)
 if Meta.remoteCfg then remoteCfgAge=remoteCfgAge+step end
 local now=clockSec()
 if activeFetch then
  activeFetch.elapsed=activeFetch.elapsed+step
  if activeFetch.elapsed>=activeFetch.timeoutSec or (now-activeFetch.startedAt)>=activeFetch.timeoutSec then
   local f=activeFetch
   activeFetch=nil
   Meta.remoteFetching=false
   f.onTimeout("remote config timed out")
  end
 end
 local expiredRedeem=nil
 for id,item in pairs(pendingRedeem) do
  item.elapsed=item.elapsed+step
  if item.elapsed>=item.timeoutSec or (now-item.startedAt)>=item.timeoutSec then
   pendingRedeem[id]=nil
   expiredRedeem=expiredRedeem or {}
   expiredRedeem[#expiredRedeem+1]=item
  end
 end
 if expiredRedeem then
  for _,item in ipairs(expiredRedeem) do item.onTimeout("remote config timed out") end
 end
 if Meta.remoteCfg and not authInvalidated and isCacheExpired_(Meta.remoteTTL) then
  authInvalidated=true
  notify()
 end
end

function Meta.Update(dt)
 Meta.CheckTimeout(dt)
end

-- 取当前可用的远程配置表（按安全顺序吸收 SDK 预拉快照）。
function Meta.RemoteConfig()
 Meta.CheckTimeout(0)
 syncSdkSnapshot_(false)
 return Meta.remoteCfg
end

-- 取未过期且已核验的新鲜远程配置（供正式服调试权限判定用）；缺失、过期或重验中返回 nil。
function Meta.FreshRemoteConfig(opts)
 Meta.CheckTimeout(0)
 if authInvalidated then return nil end
 syncSdkSnapshot_(false)
 if not Meta.remoteCfg then return nil end
 local ttl=(type(opts)=="table" and tonumber(opts.ttl)) or Meta.remoteTTL
 if isCacheExpired_(ttl) then return nil end
 return Meta.remoteCfg
end

-- 主动刷新远程配置（带单调请求序号 + 最低接受代次防乱序覆盖 + 取代即取消旧请求 + 独立超时保护 + 单次回调保证）；
-- opts 可选：{ force=true（取代在途旧请求发起新一轮拉取）, invalidateAuth=true（重验期间隐藏正式调试权限）, timeout=秒 }。
-- onDone(ok, err) 可选，成功时 err 严格为 nil。
function Meta.RefreshRemoteConfig(onDone,opts)
 Meta.CheckTimeout(0)
 opts=opts or {}
 local force=opts.force==true
 local invalidate=opts.invalidateAuth==true
 if invalidate then authInvalidated=true end
 if not Meta.RemoteReady() then
  if force or invalidate then
   remoteSeq=remoteSeq+1
   minAcceptedSeq=remoteSeq
   cancelActiveFetch_("远程服务未就绪")
  end
  if invalidate then notify() end
  if onDone then pcall(onDone,false,"远程服务未就绪") end
  return false
 end
 if Meta.remoteFetching and not force then
  if onDone then pcall(onDone,false,"正在刷新") end
  return false
 end
 if force and activeFetch then
  cancelActiveFetch_("已被新请求取代")
 end
 local fn=type(fetchFn)=="function" and fetchFn or TelemetryKit.FetchConfigFile
 hasLiveFetch=true
 remoteSeq=remoteSeq+1
 local reqSeq=remoteSeq
 if force or invalidate then minAcceptedSeq=reqSeq end
 local timeoutSec=tonumber(opts.timeout) or Meta.remoteTimeout
 local called=false
 local function settle(fok,content,ferr,cancelled)
  if called then return end
  called=true
  if activeFetch and activeFetch.seq==reqSeq then
   activeFetch=nil
   Meta.remoteFetching=false
  end
  if fok and type(content)=="string" then lastSdkRaw=content end
  if cancelled then
   if onDone then pcall(onDone,false,ferr or "请求已取消") end
   return
  end
  if reqSeq<appliedSeq or reqSeq<minAcceptedSeq then
   notify()
   if onDone then pcall(onDone,false,"已有更新的配置") end
   return
  end
  local okCfg=false
  local errMsg=nil
  if fok then
   local cfg=applyConfig_(content,reqSeq,true)
   if cfg then
    okCfg=true
   else
    authInvalidated=true
    errMsg=ferr or "配置格式不对"
   end
  else
   authInvalidated=true
   errMsg=ferr or "网络异常"
  end
  notify()
  if onDone then pcall(onDone,okCfg,errMsg) end
 end
 activeFetch={
  seq=reqSeq,
  elapsed=0,
  startedAt=clockSec(),
  timeoutSec=timeoutSec,
  onTimeout=function(msg) settle(false,nil,msg,false) end,
  onCancel=function(msg) settle(false,nil,msg,true) end,
 }
 Meta.remoteFetching=true
 notify()
 local ok,err=pcall(fn,Meta.remoteFile,function(fok,content,ferr) settle(fok,content,ferr,false) end)
 if not ok then
  settle(false,nil,tostring(err),false)
  return false
 end
 return true
end

-- 给 RedeemKit.new 直接用的远程拉取与回退函数对（与 RefreshRemoteConfig 共用单调请求序号，旧响应与旧版本均不得覆盖新配置）。
function Meta.RedeemRemote()
 local remote=function(done)
  Meta.CheckTimeout(0)
  if not Meta.RemoteReady() then
   syncSdkSnapshot_(true)
   if Meta.remoteCfg and not isCacheExpired_(Meta.redeemFallbackTTL) then
    return done(true,Meta.remoteCfg)
   end
   if Env.IsDev() and not Meta.remoteCfg then return done(true,{codes={},hashes={}}) end
   return done(false,nil,"远程服务未就绪")
  end
  local fn=type(fetchFn)=="function" and fetchFn or TelemetryKit.FetchConfigFile
  hasLiveFetch=true
  remoteSeq=remoteSeq+1
  local reqSeq=remoteSeq
  pendingRedeemId=pendingRedeemId+1
  local pid=pendingRedeemId
  local called=false
  local function settle(fok,content,ferr)
   if called then return end
   called=true
   pendingRedeem[pid]=nil
   if fok and type(content)=="string" then lastSdkRaw=content end
   if reqSeq<appliedSeq or reqSeq<minAcceptedSeq then
    -- 已有更新的远端配置生效，绝不用慢到的旧响应覆盖，把较新配置（未过期）交给本次兑换核验
    if Meta.remoteCfg and not isCacheExpired_(Meta.redeemFallbackTTL) then return done(true,Meta.remoteCfg) end
    return done(false,nil,"配置已更新，请重试")
   end
   if fok then
    local cfg=applyConfig_(content,reqSeq,false)
    if cfg then return done(true,cfg) end
    return done(false,nil,ferr or "配置格式不对")
   end
   done(false,nil,ferr)
  end
  pendingRedeem[pid]={elapsed=0,startedAt=clockSec(),timeoutSec=Meta.remoteTimeout,onTimeout=function(msg) settle(false,nil,msg) end}
  local ok,err=pcall(fn,Meta.remoteFile,settle)
  if not ok then settle(false,nil,tostring(err)) end
 end
 local fallback=function()
  Meta.CheckTimeout(0)
  syncSdkSnapshot_(true)
  if not Meta.remoteCfg then return nil end
  if isCacheExpired_(Meta.redeemFallbackTTL) then return nil end
  return Meta.remoteCfg
 end
 return remote,fallback
end

-- 调试权限双重核验（身份 + 状态，正式服默认要求新鲜已核验的远程配置 fail-closed；本地 -sumeru_dev 不受锁死）。
function Meta.AdminSource(uid,opts)
 local o={}
 for k,v in pairs(opts or {}) do o[k]=v end
 if o.requireRemote==nil then o.requireRemote=(Meta.remoteFile~="") end
 local cfg=Meta.FreshRemoteConfig(o)
 return Env.AdminSource(uid~=nil and uid or RedeemKit.UserId(),Meta.admins,cfg,o)
end

function Meta.IsAdmin(uid,opts)
 local ok=Meta.AdminSource(uid,opts)
 return ok==true
end

function Meta.HasFlag(feature,uid,opts)
 local o={};for k,v in pairs(opts or {}) do o[k]=v end;o.feature=feature
 return Meta.IsAdmin(uid,o)
end

local function isUserActive(rule,nowTs)
 if rule==true then return true end
 if type(rule)~="table" or rule.enabled~=true then return false end
 if rule.expire~=nil then
  local exp=Env.ParseExpire(rule.expire,8)
  if not exp or nowTs>exp then return false end
 end
 if rule.flags~=nil then
  if type(rule.flags)~="table" then return false end
  local pv=rule.flags.panel
  if pv~=nil and type(pv)~="boolean" then return false end
  if pv==false then return false end
 end
 return true
end

-- 汇总当前远程配置状态（给调试面板展示；与运行时共用同一套有效条目与总闸判定）。
function Meta.RemoteSummary()
 local cfg=Meta.RemoteConfig()
 if not cfg then return nil end
 local nowTs=os.time()
 local okT,st=pcall(function() return common and common.get_server_time and common.get_server_time() end)
 if okT and type(st)=="number" and st>1000000000 then nowTs=math.floor(st) end
 local function countCodes(t)
  local active,total=0,0
  if type(t)=="table" then
   for _,e in pairs(t) do
    total=total+1
    if RedeemKit.IsActiveEntry(e,nowTs,8) then active=active+1 end
   end
  end
  return active,total
 end
 local dbg=type(cfg.debug)=="table" and cfg.debug or nil
 local users,usersOn=0,0
 if dbg and type(dbg.users)=="table" then
  for _,u in pairs(dbg.users) do
   users=users+1
   if isUserActive(u,nowTs) then usersOn=usersOn+1 end
  end
 elseif type(cfg.admins)=="table" then
  users=#cfg.admins;usersOn=#cfg.admins
 end
 local pub,pubTotal=countCodes(cfg.codes)
 local priv,privTotal=countCodes(cfg.hashes)
 return {
  debugEnabled=not isDebugClosed_(cfg),
  redeemEnabled=not isRedeemClosed_(cfg),
  pub=pub,
  priv=priv,
  pubTotal=pubTotal,
  privTotal=privTotal,
  users=users,
  usersOn=usersOn,
 }
end

-- 统一版本号文案（暗号）：普通玩家小写 v（如「老街铁匠铺 · v1.0.35」），具备调试权限大写 V（如「老街铁匠铺 · V1.0.35」）。
function Meta.VersionText(nameOverride)
 local title=nameOverride~=nil and tostring(nameOverride) or Meta.name
 local ver=Meta.version
 if ver=="" then return title end
 local pre=Meta.IsAdmin() and "V" or "v"
 if title=="" then return pre..ver end
 return title.." · "..pre..ver
end

return Meta
