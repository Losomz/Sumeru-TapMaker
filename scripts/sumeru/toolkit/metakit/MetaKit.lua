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
 local v=cfg.version
 if type(v)=="number" and v==v and v~=math.huge and v~=-math.huge and math.floor(v)==v and v>=1 then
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

local function deepCopy_(v,seen)
 if type(v)~="table" then return v end
 seen=seen or {}
 if seen[v] then return seen[v] end
 local out={}
 seen[v]=out
 for k,val in pairs(v) do out[deepCopy_(k,seen)]=deepCopy_(val,seen) end
 return out
end

local function tighterExpire_(curExp,incExp)
 if incExp==nil then return curExp end
 local incTs=Env.ParseExpire(incExp,8)
 if not incTs then return incExp end -- 非法过期串在运行时按 fail-closed 拒绝，比合法日期更严
 if curExp==nil then return incExp end
 local curTs=Env.ParseExpire(curExp,8)
 if not curTs then return curExp end
 return incTs<curTs and incExp or curExp
end

local function uidSet_(u)
 if u==nil then return nil,true end
 local set,n={},0
 if type(u)=="table" then
  if next(u)==nil then return nil,false end
  for k,v in pairs(u) do
   if type(k)=="number" then
    local id=Env.IdKey(v);if id=="" then return nil,false end
    set[id]=true;n=n+1
   elseif v==true then
    local id=Env.IdKey(k);if id=="" then return nil,false end
    set[id]=true;n=n+1
   elseif v~=false then
    return nil,false
   end
  end
  return n>0 and set or nil,n>0
 elseif type(u)=="string" or type(u)=="number" then
  local id=Env.IdKey(u);if id=="" then return nil,false end
  set[id]=true
  return set,true
 end
 return nil,false
end

local function intersectUids_(curUid,incUid)
 if incUid==nil then return curUid end
 local incSet,incOk=uidSet_(incUid)
 if not incOk then return {} end -- 非法 uid 在运行时按 fail-closed 拒绝，比合法 uid 更严
 if curUid==nil then return deepCopy_(incUid) end
 local curSet,curOk=uidSet_(curUid)
 if not curOk then return curUid end
 local out={}
 for id in pairs(curSet) do if incSet[id] then out[#out+1]=id end end
 if #out==0 then return {} end -- 交集为空：无人可领（fail-closed）
 return #out==1 and out[1] or out
end

local function listHas_(list,id)
 if type(list)~="table" or id=="" then return false end
 if list[id]==true then return true end
 for _,v in ipairs(list) do
  local k=Env.IdKey(v)
  if k~="" and k==id then return true end
 end
 for k,v in pairs(list) do
  if v==true and Env.IdKey(k)==id then return true end
 end
 return false
end

local function collectDeniedList_(list,outMap,outArr)
 if type(list)~="table" then return false end
 local added=false
 for _,v in ipairs(list) do
  local id=Env.IdKey(v)
  if id~="" and not outMap[id] then outMap[id]=true;outArr[#outArr+1]=id;added=true end
 end
 for k,v in pairs(list) do
  if v==true and type(k)~="number" then
   local id=Env.IdKey(k)
   if id~="" and not outMap[id] then outMap[id]=true;outArr[#outArr+1]=id;added=true end
  end
 end
 return added
end

local function tightenEntry_(curEntry,incEntry)
 if type(incEntry)~="table" then return {enabled=false} end
 local c=curEntry
 if type(c)~="table" then return curEntry end
 if c[1]~=nil then c={items=deepCopy_(c)} else c=deepCopy_(c) end
 local inc=incEntry[1]~=nil and {items=incEntry} or incEntry
 if inc.disabled==true or inc.enabled==false
  or (inc.disabled~=nil and type(inc.disabled)~="boolean")
  or (inc.enabled~=nil and type(inc.enabled)~="boolean") then
  c.enabled=false
  return c
 end
 if inc.items~=nil and not RedeemKit.IsActiveEntry({items=inc.items},nil,8) then
  c.enabled=false
  return c
 end
 c.expire=tighterExpire_(c.expire,inc.expire)
 c.uid=intersectUids_(c.uid,inc.uid)
 return c
end

local function findNormalizedKey_(map,normKey)
 if type(map)~="table" then return nil,nil end
 if map[normKey]~=nil then return normKey,map[normKey] end
 for k,v in pairs(map) do
  if RedeemKit.Normalize(k):lower()==normKey then return k,v end
 end
 return nil,nil
end

-- 单调收紧合并（Restrictive Intersection）：只从 incoming 吸收更严格的限制（总闸关闭、单用户禁用/收紧过期/关 flag、
-- 本地白名单新增受限规则、disabledAdmins 数组/字典并集、旧 admins 交集、单码停用/删码/清空奖品/收紧过期/交集限号），
-- 绝不修复畸形字段以放宽权限，绝不新增或恢复任何授权、单用户、总闸或可领码。
local function mergeRestrictions_(cur,inc)
 if type(cur)~="table" or type(inc)~="table" then return cur,false end
 local m=deepCopy_(cur)
 local tightenedDebug=false
 -- 0. 原有畸形 debug / users 保持熔断，绝不替换为健康空表导致放宽
 if cur.debug~=nil and type(cur.debug)~="table" then
  m.debug={enabled=false}
  tightenedDebug=true
 elseif type(cur.debug)=="table" and cur.debug.users~=nil and type(cur.debug.users)~="table" then
  m.debug.enabled=false
  tightenedDebug=true
 end
 -- 1. debug 总闸收紧
 if isDebugClosed_(inc) then
  if type(m.debug)~="table" then m.debug={} end
  if not isDebugClosed_(m) then tightenedDebug=true end
  m.debug.enabled=false
 end
 -- 2. disabledAdmins 并集收紧（同时兼容数组与 {[uid]=true} 字典格式）
 if type(m.disabledAdmins)=="table" or type(inc.disabledAdmins)=="table" then
  local existing={}
  local list={}
  collectDeniedList_(m.disabledAdmins,existing,list)
  if collectDeniedList_(inc.disabledAdmins,existing,list) then tightenedDebug=true end
  if #list>0 then m.disabledAdmins=list end
 end
 -- 3. debug.users 单用户收紧（永不新增启用用户，永不把禁用/布尔 false/畸形用户改回启用；对本地/旧白名单账号保留新增的过期或关 flag 限制）
 if type(inc.debug)=="table" and inc.debug.users~=nil and type(inc.debug.users)~="table" then
  if type(m.debug)~="table" then m.debug={} end
  m.debug.enabled=false
  tightenedDebug=true
 elseif type(inc.debug)=="table" and inc.debug.users==nil then
  -- 新快照显式提供了 debug 段但省略了 users：移除/禁用原远程 users 授权（不影响本地白名单若未显式禁用）
  if type(m.debug)=="table" and type(m.debug.users)=="table" then
   for k,v in pairs(m.debug.users) do
    if v==true or (type(v)=="table" and v.enabled==true) then
     m.debug.users[k]={enabled=false}
     tightenedDebug=true
    end
   end
  end
 end
 local incUsers=type(inc.debug)=="table" and type(inc.debug.users)=="table" and inc.debug.users or nil
 if incUsers then
  if type(m.debug)~="table" then m.debug={enabled=not isDebugClosed_(m),users={}} end
  if m.debug.users==nil then m.debug.users={} end
  if type(m.debug.users)=="table" then
   local curById={}
   for k,v in pairs(m.debug.users) do
    local id=Env.IdKey(k)
    if id~="" then
     curById[id]=k
     -- 原有畸形规则（非布尔/非表或 flags 非法）直接固化为禁用，绝不因合并被清掉
     if type(v)=="table" and v.flags~=nil then
      if type(v.flags)~="table" then
       m.debug.users[k]={enabled=false}
      else
       for _,fv in pairs(v.flags) do
        if type(fv)~="boolean" then m.debug.users[k]={enabled=false};break end
       end
      end
     end
    end
   end
   for rawK,incRule in pairs(incUsers) do
    local id=Env.IdKey(rawK)
    if id~="" then
     local curKey=curById[id]
     local curRule=nil
     if curKey~=nil then curRule=m.debug.users[curKey] end
     local incDisables=(incRule==false) or (type(incRule)~="table" and incRule~=true)
      or (type(incRule)=="table" and incRule.enabled~=true)
     if incDisables then
      m.debug.users[curKey or id]={enabled=false}
      tightenedDebug=true
     elseif type(incRule)=="table" then
      if curRule~=nil then
       -- curRule==false 或 disabled/畸形时直接保持禁用，绝不进入白名单补录分支
       if curRule~=false then
        local baseRule=curRule==true and {enabled=true} or (type(curRule)=="table" and curRule or nil)
        if baseRule and baseRule.enabled==true then
         baseRule.expire=tighterExpire_(baseRule.expire,incRule.expire)
         if incRule.flags~=nil then
          if type(incRule.flags)~="table" then
           baseRule.enabled=false
          else
           baseRule.flags=type(baseRule.flags)=="table" and baseRule.flags or {}
           for fk,fv in pairs(incRule.flags) do
            if fv==false or type(fv)~="boolean" then baseRule.flags[fk]=false end
           end
          end
         end
         m.debug.users[curKey or id]=baseRule
        end
       end
      elseif listHas_(Meta.admins,id) or listHas_(cur.admins,id) then
       -- 本地白名单或旧 admins 原本放行此账号：若新快照为其增加了 expire 或关闭/非法 flag，必须落入 users 收紧
       if incRule.flags~=nil and type(incRule.flags)~="table" then
        m.debug.users[id]={enabled=false}
        tightenedDebug=true
       else
        local restrictedFlags={}
        local hasFlagRestrict=false
        if type(incRule.flags)=="table" then
         for fk,fv in pairs(incRule.flags) do
          if fv==false or type(fv)~="boolean" then restrictedFlags[fk]=false;hasFlagRestrict=true end
         end
        end
        if incRule.expire~=nil or hasFlagRestrict then
         m.debug.users[id]={
          enabled=true,
          expire=incRule.expire,
          flags=hasFlagRestrict and restrictedFlags or nil,
         }
         tightenedDebug=true
        end
       end
      end
     end
    end
   end
   -- 现存用户若在 incoming.debug.users 中已被移除，同样按交集收紧为禁用
   local incById={}
   for rawK in pairs(incUsers) do local id=Env.IdKey(rawK);if id~="" then incById[id]=true end end
   for id,curKey in pairs(curById) do
    if not incById[id] then
     m.debug.users[curKey]={enabled=false}
     tightenedDebug=true
    end
   end
  end
 end
 -- 3b. 旧版 admins 列表交集收紧（兼容数组与字典格式，若 incoming 移除旧成员则一并收紧）
 if type(m.admins)=="table" and type(inc.admins)=="table" then
  local kept,seen={},{}
  for _,v in ipairs(m.admins) do
   local id=Env.IdKey(v)
   if id~="" and not seen[id] and listHas_(inc.admins,id) then seen[id]=true;kept[#kept+1]=id end
  end
  for k,v in pairs(m.admins) do
   if v==true and type(k)~="number" then
    local id=Env.IdKey(k)
    if id~="" and not seen[id] and listHas_(inc.admins,id) then seen[id]=true;kept[#kept+1]=id end
   end
  end
  m.admins=kept
 end
 -- 4. redeem 总闸收紧
 if isRedeemClosed_(inc) then
  if type(m.redeem)~="table" then m.redeem={} end
  m.redeem.enabled=false
 end
 -- 5. codes / hashes 逐项收紧（永不新增码，永不重新启用停用码；若 incoming 对应表删除该码或字段畸形同样收紧为停用）
 if type(m.codes)=="table" then
  if inc.codes~=nil and type(inc.codes)~="table" then
   for ck in pairs(m.codes) do m.codes[ck]={enabled=false} end
  elseif type(inc.codes)=="table" then
   for ck,ce in pairs(m.codes) do
    local nk=RedeemKit.Normalize(ck):lower()
    local _,ie=findNormalizedKey_(inc.codes,nk)
    if ie~=nil then m.codes[ck]=tightenEntry_(ce,ie) else m.codes[ck]={enabled=false} end
   end
  end
 end
 if type(m.hashes)=="table" then
  if inc.hashes~=nil and type(inc.hashes)~="table" then
   for hk in pairs(m.hashes) do m.hashes[hk]={enabled=false} end
  elseif type(inc.hashes)=="table" then
   for hk,he in pairs(m.hashes) do
    local nk=tostring(hk):lower()
    local ie=inc.hashes[hk]
    if ie==nil then
     for ik,iv in pairs(inc.hashes) do if tostring(ik):lower()==nk then ie=iv;break end end
    end
    if ie~=nil then m.hashes[hk]=tightenEntry_(he,ie) else m.hashes[hk]={enabled=false} end
   end
  end
 end
 return m,tightenedDebug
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
 local prevLockedRaw=lastSdkRaw
 cancelActiveFetch_("配置已重置")
 Meta.remoteCfg=nil
 Meta.remoteCfgAt=nil
 Meta.remoteFetching=false
 remoteCfgAge=0
 maxVersion=nil
 hasLiveFetch=false
 authInvalidated=invalidateAuth==true
 if captureSdkRaw then
  lastSdkRaw=readCurrentSdkRaw_()
 elseif prevLockedRaw~=nil and readCurrentSdkRaw_()==prevLockedRaw then
  -- 仅切时钟等重设时，若底层仍是已锁定的同一份旧快照，不将其当冷启动重新导入
  lastSdkRaw=prevLockedRaw
 else
  lastSdkRaw=nil
 end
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
 local sourceChanged=(Meta.remoteFile~=prevFile or getFn~=prevGet)
 if cfg.clearCache==true or sourceChanged or fetchFn~=prevFetch or readyFn~=prevReady or clockFn~=prevClock then
  if sourceChanged then lastSdkRaw=nil end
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
  -- 一旦建立过正整数版本下限，禁止低版本或缺失版本号的配置覆盖/放宽
  if maxVersion~=nil and (nv==nil or nv<maxVersion) then return nil end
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

-- 审慎吸收 SDK 预拉快照：
-- 1. 冷启动尚未现拉/清缓存/重验时，可作为初始缓存；
-- 2. 一旦已有 Meta.remoteCfg，无序 SDK 快照绝不整表替换、绝不降级版本、绝不延长 TTL、绝不新增/恢复任何账号或单码，
--    只通过 mergeRestrictions_ 单调合并新增的禁止条件（总闸、账号、flag、单码、限领）。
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
 local merged,tightenedDbg=mergeRestrictions_(Meta.remoteCfg,cfg)
 if nv~=nil then maxVersion=math.max(maxVersion or 0,nv);merged.version=maxVersion end
 Meta.remoteCfg=merged
 if tightenedDbg and isDebugClosed_(merged) then authInvalidated=true end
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

-- 取当前可用的远程配置表（按单调收紧原则吸收 SDK 预拉快照）。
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

-- 主动刷新远程配置（先安装新请求再通知旧回调防重入覆盖 + 单调序号与版本下限 + 独立超时保护 + 单次回调保证）；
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
 local prevFetch=force and activeFetch or nil
 local fn=type(fetchFn)=="function" and fetchFn or TelemetryKit.FetchConfigFile
 hasLiveFetch=true
 remoteSeq=remoteSeq+1
 local reqSeq=remoteSeq
 if force or invalidate then minAcceptedSeq=reqSeq end
 local timeoutSec=tonumber(opts.timeout) or Meta.remoteTimeout
 local called=false
 local myFetch
 local function settle(fok,content,ferr,cancelled)
  if called then return end
  called=true
  if activeFetch==myFetch then
   activeFetch=nil
   Meta.remoteFetching=false
  end
  if fok and type(content)=="string" then lastSdkRaw=content end
  if cancelled then
   if onDone then pcall(onDone,false,ferr or "请求已取消") end
   return
  end
  if reqSeq<appliedSeq or reqSeq<minAcceptedSeq then
   -- 旧响应绝不放宽或授予权限，但若携带更新/同版收紧条件仍单调合并进缓存并推进版本下限
   local incCfg=fok and RedeemKit.ParseRemote(content,globalJson()) or nil
   if incCfg and Meta.remoteCfg then
    local nv=cfgVersion_(incCfg)
    if maxVersion==nil or nv==nil or nv>=maxVersion then
     local merged,tightenedDbg=mergeRestrictions_(Meta.remoteCfg,incCfg)
     if nv~=nil then maxVersion=math.max(maxVersion or 0,nv);merged.version=maxVersion end
     Meta.remoteCfg=merged
     if tightenedDbg and isDebugClosed_(merged) then authInvalidated=true end
    end
   end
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
 myFetch={
  seq=reqSeq,
  elapsed=0,
  startedAt=clockSec(),
  timeoutSec=timeoutSec,
  onTimeout=function(msg) settle(false,nil,msg,false) end,
  onCancel=function(msg) settle(false,nil,msg,true) end,
 }
 activeFetch=myFetch
 Meta.remoteFetching=true
 if prevFetch and prevFetch.onCancel then prevFetch.onCancel("已被新请求取代") end
 if activeFetch~=myFetch then
  settle(false,nil,"已被新请求取代",true)
  return false
 end
 notify()
 local ok,err=pcall(fn,Meta.remoteFile,function(fok,content,ferr) settle(fok,content,ferr,false) end)
 if not ok then
  settle(false,nil,tostring(err),false)
  return false
 end
 return true
end

-- 给 RedeemKit.new 直接用的远程拉取与回退函数对（共用单调序号；被强制重验取代且新配置尚未生效时拒绝拿旧开启缓存结算）。
function Meta.RedeemRemote()
 local remote=function(done)
  Meta.CheckTimeout(0)
  if not Meta.RemoteReady() then
   syncSdkSnapshot_(true)
   if appliedSeq>=minAcceptedSeq and Meta.remoteCfg and not isCacheExpired_(Meta.redeemFallbackTTL) then
    return done(true,Meta.remoteCfg)
   end
   if Env.IsDev() and not Meta.remoteCfg then return done(true,{codes={},hashes={}}) end
   return done(false,nil,"远程服务未就绪",true)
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
    -- 先单调吸收本次响应里任何新增的关闸/停用限制（绝不放宽，绝不解除重验）
    local incCfg=fok and RedeemKit.ParseRemote(content,globalJson()) or nil
    if incCfg then
     local nv=cfgVersion_(incCfg)
     if maxVersion==nil or nv==nil or nv>=maxVersion then
      if Meta.remoteCfg then
       local merged,tightenedDbg=mergeRestrictions_(Meta.remoteCfg,incCfg)
       if nv~=nil then maxVersion=math.max(maxVersion or 0,nv);merged.version=maxVersion end
       Meta.remoteCfg=merged
       if tightenedDbg and isDebugClosed_(merged) then authInvalidated=true end
      elseif isRedeemClosed_(incCfg) then
       Meta.remoteCfg=incCfg
       Meta.remoteCfgAt=clockSec()
       remoteCfgAge=0
       if nv~=nil then maxVersion=math.max(maxVersion or 0,nv) end
      end
     end
    end
    -- 只有更新的重验请求已真正生效（appliedSeq >= minAcceptedSeq）才用已确认的新缓存结算；
    -- 否则禁止回退旧开启缓存（传 noFallback=true），直接提示重试
    if appliedSeq>=minAcceptedSeq and Meta.remoteCfg and not isCacheExpired_(Meta.redeemFallbackTTL) then
     return done(true,Meta.remoteCfg)
    end
    return done(false,nil,"配置更新中，请重试",true)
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
  -- 若新一轮强制重验尚未确认生效（appliedSeq < minAcceptedSeq），禁止通用失败/超时回退拿旧缓存发奖
  if appliedSeq<minAcceptedSeq then return nil end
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
