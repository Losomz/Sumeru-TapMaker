-- 核心全局元数据 Model（注册名 "Meta"）：全项目单一事实来源。
-- 统一管理：游戏名、唯一包版本号（release.js / TelemetryKit / 设置页 / 调试面板共用）、存档版本号与存档名、
-- 项目本地管理员白名单、以及 GameAlgo 远程配置文件（redeem.json，同时托管动态兑换码和远程 admins 名单）。
local Env=require("sumeru.toolkit.envkit")
local RedeemKit=require("sumeru.toolkit.redeemkit")
local TelemetryKit=require("sumeru.toolkit.telemetrykit")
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
Meta.remoteCfg=nil
Meta.remoteCfgAt=nil
Meta.remoteFetching=false

local fetchFn=nil
local getFn=nil
local readyFn=nil
local listeners={}

local function notify()
 for fn in pairs(listeners) do pcall(fn) end
end

local function globalJson()
 local ok,v=pcall(function() return cjson end)
 return ok and v or nil
end

-- 启动时声明一次（建议放在项目固定文件 scripts/game/config/AppMeta.lua，release.js 只改这一处 version）。
-- cfg：name、version、saveVersion、saveKey、cloudKey、admins（项目本地白名单，不要写进框架）、remoteFile、
--      fetchConfig(name,cb)、getConfig(name)、remoteReady()（不传时默认桥接 TelemetryKit）。
function Meta.Setup(cfg)
 cfg=cfg or {}
 if cfg.name~=nil then Meta.name=tostring(cfg.name) end
 if cfg.version~=nil then Meta.version=tostring(cfg.version) end
 if cfg.saveVersion~=nil then Meta.saveVersion=math.floor(tonumber(cfg.saveVersion) or 1) end
 if cfg.saveKey~=nil then Meta.saveKey=tostring(cfg.saveKey) end
 if cfg.cloudKey~=nil then Meta.cloudKey=tostring(cfg.cloudKey) end
 if cfg.admins~=nil then Meta.admins=cfg.admins end
 if cfg.remoteFile~=nil then Meta.remoteFile=tostring(cfg.remoteFile) end
 fetchFn=cfg.fetchConfig
 getFn=cfg.getConfig
 readyFn=cfg.remoteReady
 return Meta
end

-- 订阅元数据/远程配置变化（用于触发界面刷新）；返回取消函数。
function Meta.OnChange(fn)
 if type(fn)~="function" then return function() end end
 listeners[fn]=true
 return function() listeners[fn]=nil end
end

-- 通用标准存档片段：各游戏共用的基础字段，业务 Schema 可直接混入保持字段名统一。
function Meta.BaseSchema(opts)
 opts=opts or {}
 local base={
  settings={music=true,sfx=true,shake=true},
  redeemed={},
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

-- 解析并缓存远程配置表（字符串按 JSON 解，表直接用）。
function Meta.SetRemoteConfig(raw)
 local cfg=RedeemKit.ParseRemote(raw,globalJson())
 if not cfg then return nil end
 Meta.remoteCfg=cfg
 Meta.remoteCfgAt=os.time()
 notify()
 return cfg
end

-- 取当前可用的远程配置表：优先内存缓存，其次读 SDK 启动预拉缓存。
function Meta.RemoteConfig()
 if Meta.remoteCfg then return Meta.remoteCfg end
 local fn=type(getFn)=="function" and getFn or TelemetryKit.GetConfigFile
 local ok,raw=pcall(fn,Meta.remoteFile)
 if ok and raw then return Meta.SetRemoteConfig(raw) end
 return nil
end

-- 主动刷新远程配置（防重入）；onDone(ok, err) 可选。
function Meta.RefreshRemoteConfig(onDone)
 if not Meta.RemoteReady() then
  if onDone then onDone(false,"远程服务未就绪") end
  return false
 end
 if Meta.remoteFetching then
  if onDone then onDone(false,"正在刷新") end
  return false
 end
 local fn=type(fetchFn)=="function" and fetchFn or TelemetryKit.FetchConfigFile
 Meta.remoteFetching=true
 notify()
 local ok,err=pcall(fn,Meta.remoteFile,function(fok,content,ferr)
  Meta.remoteFetching=false
  local cfg=fok and Meta.SetRemoteConfig(content) or nil
  notify()
  if onDone then onDone(cfg~=nil,cfg and nil or (ferr or "配置格式不对")) end
 end)
 if not ok then
  Meta.remoteFetching=false
  notify()
  if onDone then onDone(false,tostring(err)) end
  return false
 end
 return true
end

-- 给 RedeemKit.new 直接用的远程拉取与回退函数对；未初始化 SDK（如离线自检）时走空表不误报网络错。
function Meta.RedeemRemote()
 local remote=function(done)
  if not Meta.RemoteReady() then return done(true,Meta.remoteCfg or {codes={},hashes={}}) end
  local fn=type(fetchFn)=="function" and fetchFn or TelemetryKit.FetchConfigFile
  local ok,err=pcall(fn,Meta.remoteFile,function(fok,content,ferr)
   if fok and content then Meta.SetRemoteConfig(content) end
   done(fok,content,ferr)
  end)
  if not ok then done(false,nil,tostring(err)) end
 end
 local fallback=function()
  return Meta.remoteCfg or (type(getFn)=="function" and getFn(Meta.remoteFile) or TelemetryKit.GetConfigFile(Meta.remoteFile))
 end
 return remote,fallback
end

-- 调试权限双重核验（身份 + 状态，不动 Env.dev，不影响线上广告与正式数据）。
function Meta.AdminSource(uid,opts)
 return Env.AdminSource(uid~=nil and uid or RedeemKit.UserId(),Meta.admins,Meta.RemoteConfig(),opts)
end

function Meta.IsAdmin(uid,opts)
 local ok=Meta.AdminSource(uid,opts)
 return ok==true
end

function Meta.HasFlag(feature,uid,opts)
 local o={};for k,v in pairs(opts or {}) do o[k]=v end;o.feature=feature
 return Meta.IsAdmin(uid,o)
end

-- 汇总当前远程配置状态（给调试面板展示）。
function Meta.RemoteSummary()
 local cfg=Meta.RemoteConfig()
 if not cfg then return nil end
 local function countKeys(t) local n=0;if type(t)=="table" then for _ in pairs(t) do n=n+1 end end;return n end
 local dbg=type(cfg.debug)=="table" and cfg.debug or nil
 local users,usersOn=0,0
 if dbg and type(dbg.users)=="table" then
  for _,u in pairs(dbg.users) do
   users=users+1
   if u==true or (type(u)=="table" and u.enabled~=false) then usersOn=usersOn+1 end
  end
 elseif type(cfg.admins)=="table" then
  users=#cfg.admins;usersOn=#cfg.admins
 end
 local redeemOn=not (type(cfg.redeem)=="table" and cfg.redeem.enabled==false) and cfg.redeemEnabled~=false
 return {
  debugEnabled=not (dbg and dbg.enabled==false),
  redeemEnabled=redeemOn,
  pub=countKeys(cfg.codes),
  priv=countKeys(cfg.hashes),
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
