-- 兑换码，三种来源：
-- 1. 游戏内置码：码和奖品写在游戏配置里，本地判断，领过的记进游戏存档，同一个存档一个码只能领一次。不连网，Maker 真机能用。
-- 2. 远程配置码（如 GameAlgo 远程 JSON）：通过 opts.remote 现拉最新配置，支持公开长期/短期码（codes）、哈希防抓包私发码（hashes）、
--    停用（disabled）、过期日期（expire，按北京时间）、绑定账号（uid）、以及正负数量增减道具；不用发版，推配置即生效。
-- 3. TapTap 礼包「无服务器兑换」：码交给 TapTap 判断（有效、用过、每人限领、过期、库存），按返回的奖品发奖。
--    Maker 真机会拦这个地址（不在网络白名单里，只能找 Maker 团队加），开通前只在电脑上能用。
-- 顺序：先认内置码 → 未命中走远程配置（配了 opts.remote）→ 仍未命中再走 TapTap（配了 clientId）。
local Sha1=require("sumeru.toolkit.redeemkit.Sha1")
local Env=require("sumeru.toolkit.envkit")

local RedeemKit={};RedeemKit.__index=RedeemKit

local HOSTS={cn="https://poster-api.xd.cn",global="https://poster-api.xd.com"}
local PATH="/api/v1.0/cdk/game/submit-simple"
local NONCE="abcdefghijklmnopqrstuvwxyz0123456789"

local sha256Checked,sha256Mod=false,nil
local function defaultSha256()
 if not sha256Checked then
  sha256Checked=true
  local ok,mod=pcall(require,"sdk.Sha256")
  if ok and type(mod)=="table" and type(mod.hex)=="function" then sha256Mod=mod end
 end
 return sha256Mod
end

-- 给玩家看的提示，一句短话；游戏可用 opts.messages 按键覆盖。数字键是 TapTap 返回的错误码。
-- 为防撞码探测，码不存在 / 限号不符 / 已停用 / 已过期 / 已领完对外一律统一为「兑换码无效」（内部 res.code 仍保留精确原因供排查）。
RedeemKit.Messages={
 empty="先输入兑换码",
 no_user="登录 TapTap 后才能兑换",
 closed="兑换暂未开放",
 busy="正在兑换，稍等",
 invalid="兑换码无效",
 disabled="兑换码无效",
 wrong_user="兑换码无效",
 network="网络不好，稍后再试",
 other="兑换失败（%s）",
 [100001]="兑换码无效",[100016]="兑换码无效",
 [100025]="已经领过了",[100017]="已经领过了",
 [100006]="兑换码无效",[100012]="兑换码无效",
 [100008]="兑换码无效",
 -- 引擎（原生）遇到非 2xx 只给状态码、不给返回内容，只能按状态码认：实测码不存在是 451
 ["HTTP 451"]="兑换码无效",
}

local idKey=Env.IdKey
RedeemKit.IdKey=idKey
RedeemKit.ParseExpire=Env.ParseExpire

-- 当前 TapTap 账号的用户 ID（作为 character_id，TapTap 按它判断每人限领）；未登录、本地预览返回 nil。
function RedeemKit.UserId()
 local tries={
  function() return GetUserId() end,
  function() return clientCloud.userId end,
  function() return lobby:GetMyUserId() end,
 }
 for _,try in ipairs(tries) do
  local ok,v=pcall(try)
  if ok and v~=nil then
   v=idKey(v)
   if v~="" and v~="0" then return v end
  end
 end
 return nil
end

-- 请求签名：sha1(timestamp .. nonce_str .. client_id)，小写十六进制。
function RedeemKit.Sign(timestamp,nonce,clientId) return Sha1.hex(tostring(timestamp)..nonce..clientId) end

-- 输入规整：去掉所有空白与常见复制残留不可见字符（NBSP / 零宽空格 / BOM），大小写原样（TapTap 随机生成的码是小写，后台定制码也可能混写）。
function RedeemKit.Normalize(code)
 local s=tostring(code or "")
 s=s:gsub("\194\160","")
 s=s:gsub("\226\128[\139-\141]","")
 s=s:gsub("\239\187\191","")
 return (s:gsub("%s+",""))
end

local function globalJson() local ok,v=pcall(function() return cjson end);return ok and v or nil end

-- 校验是否为结构合法的远程配置对象（拒绝数组如 [1]、无已知配置段的对象如 {"other":1}、以及非正整数的畸形 version）。
local function isRemoteDoc(t)
 if type(t)~="table" or t[1]~=nil then return false end
 if t.version~=nil then
  local v=t.version
  if type(v)~="number" or v~=v or v==math.huge or v==-math.huge or math.floor(v)~=v or v<1 then return false end
 end
 return t.codes~=nil or t.hashes~=nil or t.debug~=nil or t.redeem~=nil or t.admins~=nil or t.disabledAdmins~=nil or t.redeemEnabled~=nil
end

-- 解析远程配置（字符串按 JSON 解，表直接校验）；结构不合法返回 nil。
function RedeemKit.ParseRemote(raw,json)
 if type(raw)=="table" then return isRemoteDoc(raw) and raw or nil end
 if type(raw)~="string" or raw=="" then return nil end
 local j=json or globalJson()
 if not j or type(j.decode)~="function" then return nil end
 local ok,t=pcall(j.decode,raw)
 return ok and isRemoteDoc(t) and t or nil
end

-- 默认服务器时间：有 Maker common.get_server_time() 且有效时优先用（防改手机时间绕过期），否则退回 now()。
local function defaultServerTime(nowFn)
 local ok,t=pcall(function() return common and common.get_server_time and common.get_server_time() end)
 if ok and type(t)=="number" and t>1000000000 then return math.floor(t) end
 return math.floor(nowFn())
end

-- 奖品表规整：允许非零整数（支持正数发放、负数扣减），保留可选品质字段 q。
local function extractItems(list,allowNeg)
 if type(list)~="table" then return {} end
 if list.name~=nil then list={list} end
 local out={}
 for _,it in ipairs(list) do
  if type(it)=="table" and it.name~=nil then
   local name=tostring(it.name)
   local raw=tonumber(it.number or it.num) or 0
   local n=raw>=0 and math.floor(raw) or math.ceil(raw)
   if name~="" and (allowNeg and n~=0 or n>0) then out[#out+1]={name=name,number=n,q=it.q} end
  end
 end
 return out
end

-- opts：clientId（开发者中心「游戏服务 → 应用配置」）、region（cn/global，默认 cn）、
-- json（有 encode/decode 的编解码器，默认全局 cjson）、messages（覆盖提示）；
-- simulate=true（桌面本地开发）：没配 clientId 时不连 TapTap，每个码第一次按成功回调、发 simulateItems，
-- 同一个码再兑提示「已经领过了」，只用来走通发奖和提示；配了 clientId 就照常请求 TapTap。
-- codes：游戏内置码 {[码]={{name,number},...}}，大小写不分；redeemed：返回存档里记已领内置/远程码的表的函数（不给只记在内存里）。
-- remote：function(done) 现拉远程配置，完成调 done(ok, jsonOrTable, err)；remoteFallback：function() 拉失败时回退的缓存配置；
-- hash：可选哈希函数（默认自动用 sdk.Sha256.hex，同时兼容内置 Sha1.hex）；serverTime：可选服务器时间戳函数；tz：过期日时区（默认 8 北京时间）。
-- 测试注入：http（同运行时 http 的接口）、userId（函数）、now（秒级时间函数）、clock（单调秒表）、random（同 math.random）。
function RedeemKit.new(opts)
 opts=opts or {}
 local self=setmetatable({},RedeemKit)
 self.clientId=tostring(opts.clientId or "")
 self.url=(opts.host or HOSTS[opts.region or "cn"] or HOSTS.cn)..PATH
 self.json=opts.json or globalJson()
 self.http=opts.http
 self.userId=opts.userId or RedeemKit.UserId
 self.now=opts.now or os.time
 self.clock=opts.clock or os.clock
 self.serverTime=opts.serverTime
 self.tz=opts.tz or 8
 self.random=opts.random or math.random
 self.timeoutMs=opts.timeoutMs or 10000
 self.userAgent=opts.userAgent or "Mozilla/5.0"
 self.messages=setmetatable(opts.messages or {},{__index=RedeemKit.Messages})
 self.simulate=opts.simulate==true
 self.simulateItems=opts.simulateItems or {{name="钻石",number=100}}
 self.simulated={}
 self.codes={}
 for c,items in pairs(opts.codes or {}) do self.codes[RedeemKit.Normalize(c):lower()]=items end
 self.remote=opts.remote
 self.remoteFallback=opts.remoteFallback
 self.hash=opts.hash
 self.redeemed=opts.redeemed
 self.localUsed={}
 self.busy=false
 self.pending_=nil
 return self
end

function RedeemKit:clockNow_()
 local ok,t=pcall(self.clock)
 if ok and type(t)=="number" then return t end
 return os.clock()
end

function RedeemKit:checkTimeout_(dt)
 local p=self.pending_
 if not p then return end
 if dt and dt>0 then p.elapsed=p.elapsed+dt end
 local now=self:clockNow_()
 if p.elapsed>=p.timeoutSec or (now-p.startedAt)>=p.timeoutSec then
  self.pending_=nil
  p.onTimeout()
 end
end

-- 推进异步兑换的独立超时兜底（防止底层 HTTP / remote 回调丢失导致 busy 永久卡死）。
function RedeemKit:Update(dt)
 self:checkTimeout_(math.max(0,tonumber(dt) or 0))
end

function RedeemKit:IsBusy()
 self:checkTimeout_(0)
 return self.busy
end

function RedeemKit:message_(key)
 local m=self.messages[key]
 if m then return m end
 return string.format(self.messages.other,tostring(key))
end

local function call(callback,ok,result)
 if type(callback)~="function" then return true end
 local fine,err=pcall(callback,ok,result)
 if not fine then print("[RedeemKit] 回调出错："..tostring(err));return false end
 return true
end

function RedeemKit:fail_(callback,key,detail,msgOverride)
 call(callback,false,{code=key,message=msgOverride or self:message_(key),detail=detail})
end

-- 若调用方显式配置了 redeemed 存储提供者，读取抛错或未返回表时严禁回退内存 localUsed，直接返回 nil,false 拒绝发奖。
function RedeemKit:readUsed_()
 if self.redeemed~=nil then
  if type(self.redeemed)~="function" then return nil,false end
  local ok,u=pcall(self.redeemed)
  if ok and type(u)=="table" then return u,true end
  print("[RedeemKit] redeemed 回调异常："..tostring(u))
  return nil,false
 end
 return self.localUsed,true
end

function RedeemKit:readUserId_()
 if type(self.userId)~="function" then return "" end
 local ok,v=pcall(self.userId)
 if not ok then print("[RedeemKit] userId 回调出错："..tostring(v));return "" end
 return idKey(v)
end

function RedeemKit:serverNow_()
 if type(self.serverTime)=="function" then
  local ok,t=pcall(self.serverTime)
  if ok and type(t)=="number" and t>0 then return math.floor(t) end
 end
 return defaultServerTime(self.now)
end

-- 解析奖品：优先 content_obj，没有时把 content（嵌套的 JSON 字符串）再解一次。
function RedeemKit:items_(data)
 local items=data.content_obj
 if type(items)~="table" then
  local ok,c=pcall(self.json.decode,tostring(data.content or ""))
  items=ok and type(c)=="table" and c or {}
 end
 return extractItems(items,false)
end

-- 处理 TapTap 的返回：error 为 0 才算成功。
function RedeemKit:finish_(callback,status,body,err)
 self.busy=false
 self.pending_=nil
 local data
 if body and body~="" and self.json then
  local ok,v=pcall(self.json.decode,body)
  if ok and type(v)=="table" then data=v end
 end
 if not data then
  print("[RedeemKit] 兑换请求失败 status="..tostring(status).." err="..tostring(err))
  -- 有 HTTP 状态码却不是 JSON（如被拦截的 403）：带上状态码，方便玩家截图反馈
  if (tonumber(status) or 0)>=400 then return self:fail_(callback,"HTTP "..tostring(status),err) end
  return self:fail_(callback,"network",err or status)
 end
 local code=tonumber(data.error)
 if code==0 and data.success~=false then
  return call(callback,true,{activityId=data.activity_id~=nil and tostring(data.activity_id) or "",items=self:items_(data)})
 end
 local info=type(data.info)=="table" and data.info or {}
 print("[RedeemKit] 兑换失败 error="..tostring(data.error).." message="..tostring(data.message).." dev="..tostring(info.dev_message).." hint="..tostring(info.hint))
 self:fail_(callback,code or ("HTTP "..tostring(status)),data.message)
end

function RedeemKit:send_(body,done)
 local h=self.http
 if h==nil then local ok,v=pcall(function() return http end);h=ok and v or nil end
 if h==nil then return done(0,nil,"http unavailable") end
 local okPost,post=pcall(function() return HTTP_POST end)
 local ok,err=pcall(function()
  h:Create()
   :SetUrl(self.url)
   :SetMethod(okPost and post or "POST")
   :SetTimeout(self.timeoutMs)
   :AddHeader("User-Agent",self.userAgent)
   :SetContentType("application/json")
   :SetBody(body)
   :OnSuccess(function(_,res) done(res and res.statusCode or 0,res and res.dataAsString or "",nil) end)
   :OnError(function(_,status,msg) done(status or 0,nil,msg or "error") end)
   :Send()
 end)
 if not ok then done(0,nil,tostring(err)) end
end

-- 将一次兑换的已领标记读写固定在同一张表上，用 pcall 保护写入/回滚异常，并回读确认写入实际生效（防止静默忽略写入的代理表）。
local function makeMarkPair(targetUsed,rid)
 local committed=false
 local prev=nil
 local function commit()
  if committed then return true end
  local okRead,already=pcall(function() return targetUsed[rid] end)
  if not okRead then return false,"read_error" end
  if already then return false,"duplicate" end
  prev=already
  local okWrite,werr=pcall(function() targetUsed[rid]=true end)
  if not okWrite then
   print("[RedeemKit] 写入已领标记失败："..tostring(werr))
   return false,"write_error"
  end
  local okVerify,verified=pcall(function() return targetUsed[rid] end)
  if not okVerify or verified~=true then
   print("[RedeemKit] 已领标记回读校验失败，拒绝放行")
   return false,"write_error"
  end
  committed=true
  return true
 end
 local function rollback()
  if not committed then return end
  local okWrite,werr=pcall(function() targetUsed[rid]=prev end)
  if not okWrite then print("[RedeemKit] 回滚已领标记失败："..tostring(werr)) end
  committed=false
 end
 return commit,rollback
end

-- 桌面模拟：不发请求，每个码第一次成功，再兑就是「已经领过了」。
function RedeemKit:simulate_(code,deferCommit,callback)
 if self.simulated[code] then return self:fail_(callback,100025) end
 print("[RedeemKit] 模拟兑换（没配 Client ID，不连 TapTap）："..code)
 local items={}
 for i,it in ipairs(self.simulateItems) do items[i]={name=it.name,number=it.number} end
 local commit,rollback=makeMarkPair(self.simulated,code)
 if deferCommit then
  return call(callback,true,{activityId="simulate",items=items,_commit=commit,_rollback=rollback})
 end
 local okMark,reason=commit()
 if not okMark then return self:fail_(callback,reason=="duplicate" and 100025 or "other",reason) end
 if not call(callback,true,{activityId="simulate",items=items}) then rollback() end
end

-- 内置码：本地发奖，码记进 redeemed() 的表（游戏随后存档），同一个存档再兑就是「已经领过了」。activityId 是码本身。
function RedeemKit:local_(key,deferCommit,callback)
 local used,usedOk=self:readUsed_()
 if not usedOk then return self:fail_(callback,"other","redeemed unavailable") end
 local okRead,already=pcall(function() return used[key] end)
 if not okRead then return self:fail_(callback,"other","redeemed unreadable") end
 if already then return self:fail_(callback,100025) end
 local items=extractItems(self.codes[key],true)
 if #items==0 then return self:fail_(callback,"invalid") end
 local commit,rollback=makeMarkPair(used,key)
 if deferCommit then
  return call(callback,true,{activityId=key,items=items,_commit=commit,_rollback=rollback})
 end
 local okMark,reason=commit()
 if not okMark then return self:fail_(callback,reason=="duplicate" and 100025 or "other",reason) end
 if not call(callback,true,{activityId=key,items=items}) then rollback() end
end

-- 在远程配置里查找码：先查明文公开码 codes（不分大小写），再查哈希私发码 hashes（支持 SHA-256 与 SHA-1）。
function RedeemKit:findRemote_(cfg,key)
 if type(cfg.codes)=="table" then
  if cfg.codes[key]~=nil then return cfg.codes[key],key end
  for k,v in pairs(cfg.codes) do
   if RedeemKit.Normalize(k):lower()==key then return v,key end
  end
 end
 if type(cfg.hashes)=="table" then
  local salted=tostring(cfg.salt or "")..key
  local cands={}
  local hfn=self.hash
  if type(hfn)=="function" then
   local ok,h=pcall(hfn,salted)
   if ok and type(h)=="string" and h~="" then h=h:lower();cands[#cands+1]=h;cands[#cands+1]="sha256:"..h end
  else
   local s256=defaultSha256()
   if s256 then local h=s256.hex(salted):lower();cands[#cands+1]=h;cands[#cands+1]="sha256:"..h end
  end
  local s1=Sha1.hex(salted):lower();cands[#cands+1]=s1;cands[#cands+1]="sha1:"..s1
  local wanted={}
  for _,h in ipairs(cands) do
   if cfg.hashes[h]~=nil then return cfg.hashes[h],h end
   wanted[h]=true
  end
  for k,v in pairs(cfg.hashes) do
   local lk=tostring(k):lower()
   if wanted[lk] then return v,lk end
  end
 end
 return nil,nil
end

-- 严格解析限定账号（fail-closed）：未配（nil）返回 nil,true；配置为空表、非法/非整数 UID、空串等一律返回 nil,false 拒绝生效。
local function allowedUids(u)
 if u==nil then return nil,true end
 local set,n={},0
 if type(u)=="table" then
  if next(u)==nil then return nil,false end
  for k,v in pairs(u) do
   if type(k)=="number" then
    local id=idKey(v)
    if id=="" then return nil,false end
    set[id]=true;n=n+1
   elseif v==true then
    local id=idKey(k)
    if id=="" then return nil,false end
    set[id]=true;n=n+1
   elseif v~=false then
    return nil,false
   end
  end
  return n>0 and set or nil,n>0
 elseif type(u)=="string" or type(u)=="number" then
  local id=idKey(u)
  if id=="" then return nil,false end
  set[id]=true
  return set,true
 end
 return nil,false
end

-- 供 MetaKit.RemoteSummary 共享的远程条目有效性判断（状态、限号、过期、奖品与运行时口径一致）。
function RedeemKit.IsActiveEntry(entry,nowTs,tz)
 if type(entry)~="table" then return false end
 if entry[1]~=nil then entry={items=entry} end
 if entry.disabled~=nil and type(entry.disabled)~="boolean" then return false end
 if entry.enabled~=nil and type(entry.enabled)~="boolean" then return false end
 if entry.disabled==true or entry.enabled==false then return false end
 local _,uidOk=allowedUids(entry.uid)
 if not uidOk then return false end
 if entry.expire~=nil then
  local exp=Env.ParseExpire(entry.expire,tz or 8)
  if not exp or (nowTs and nowTs>exp) then return false end
 end
 return #extractItems(entry.items,true)>0
end

-- 校验远程命中的条目：状态开关（enabled=false / disabled=true）、限定账号（身份核验）、严格过期时间、本存档防重领、奖品非空（允许正负整数）。
function RedeemKit:applyRemote_(entry,matchedKey,deferCommit,callback)
 if type(entry)~="table" then return self:fail_(callback,"invalid") end
 if entry[1]~=nil then entry={items=entry} end
 if entry.disabled~=nil and type(entry.disabled)~="boolean" then return self:fail_(callback,"invalid") end
 if entry.enabled~=nil and type(entry.enabled)~="boolean" then return self:fail_(callback,"invalid") end
 if entry.disabled==true or entry.enabled==false then return self:fail_(callback,"disabled") end
 local uids,uidOk=allowedUids(entry.uid)
 if not uidOk then return self:fail_(callback,"invalid") end
 if uids then
  local uid=self:readUserId_()
  if uid=="" then return self:fail_(callback,"no_user",nil,self:message_("invalid")) end
  if not uids[uid] then return self:fail_(callback,"wrong_user") end
 end
 if entry.expire~=nil then
  local exp=Env.ParseExpire(entry.expire,self.tz)
  if not exp then return self:fail_(callback,"invalid") end
  if self:serverNow_()>exp then return self:fail_(callback,100008) end
 end
 local actId=tostring(entry.id or matchedKey)
 local rid=actId:lower()
 local used,usedOk=self:readUsed_()
 if not usedOk then return self:fail_(callback,"other","redeemed unavailable") end
 local okRead,already=pcall(function() return used[rid] end)
 if not okRead then return self:fail_(callback,"other","redeemed unreadable") end
 if already then return self:fail_(callback,100025) end
 local items=extractItems(entry.items,true)
 if #items==0 then return self:fail_(callback,"invalid") end
 local commit,rollback=makeMarkPair(used,rid)
 if deferCommit then
  return call(callback,true,{activityId=actId,items=items,_commit=commit,_rollback=rollback})
 end
 local okMark,reason=commit()
 if not okMark then return self:fail_(callback,reason=="duplicate" and 100025 or "other",reason) end
 if not call(callback,true,{activityId=actId,items=items}) then rollback() end
end

function RedeemKit:taptap_(code,deferCommit,callback)
 if self.clientId=="" or not self.json then
  if self.simulate then return self:simulate_(code,deferCommit,callback) end
  return self:fail_(callback,(next(self.codes) or self.remote) and "invalid" or "closed")
 end
 if self.busy then return self:fail_(callback,"busy") end
 local uid=self:readUserId_()
 if uid=="" then return self:fail_(callback,"no_user") end
 local ts=math.floor(self.now())
 local chars={}
 for i=1,5 do local k=self.random(1,#NONCE);chars[i]=NONCE:sub(k,k) end
 local nonce=table.concat(chars)
 local body=self.json.encode({client_id=self.clientId,gift_code=code,character_id=tostring(uid):sub(1,50),
  nonce_str=nonce,timestamp=ts,sign=RedeemKit.Sign(ts,nonce,self.clientId)})
 self.busy=true
 local done=false
 local function onDone(status,res,err)
  if done then return end
  done=true
  self.pending_=nil
  self:finish_(callback,status,res,err)
 end
 self.pending_={
  elapsed=0,
  startedAt=self:clockNow_(),
  timeoutSec=math.max(1,(tonumber(self.timeoutMs) or 10000)/1000),
  onTimeout=function() onDone(0,nil,"timeout") end,
 }
 self:send_(body,onDone)
end

function RedeemKit:redeemCore_(code,deferCommit,callback)
 self:checkTimeout_(0)
 code=RedeemKit.Normalize(code)
 if code=="" then return self:fail_(callback,"empty") end
 local key=code:lower()
 if self.codes[key] then return self:local_(key,deferCommit,callback) end
 if type(self.remote)=="function" then
  if self.busy then return self:fail_(callback,"busy") end
  self.busy=true
  local done=false
  local function onRemote(ok,raw,err,noFallback)
   if done then return end
   done=true
   self.busy=false
   self.pending_=nil
   local fine,perr=pcall(function()
    local cfg=ok and RedeemKit.ParseRemote(raw,self.json) or nil
    if not cfg and not noFallback and type(self.remoteFallback)=="function" then
     local fok,fraw=pcall(self.remoteFallback)
     if fok then cfg=RedeemKit.ParseRemote(fraw,self.json) end
    end
    if not cfg then
     print("[RedeemKit] 远程兑换配置拉取失败："..tostring(err))
     return self:fail_(callback,"network",err)
    end
    -- 远程兑换全局状态总闸：关闭或非布尔畸形值一律熔断，不匹配远程码
    if cfg.redeem~=nil and type(cfg.redeem)~="table" then return self:fail_(callback,"closed") end
    if type(cfg.redeem)=="table" and cfg.redeem.enabled~=nil and type(cfg.redeem.enabled)~="boolean" then return self:fail_(callback,"closed") end
    if cfg.redeemEnabled~=nil and type(cfg.redeemEnabled)~="boolean" then return self:fail_(callback,"closed") end
    if (type(cfg.redeem)=="table" and cfg.redeem.enabled==false) or cfg.redeemEnabled==false then
     return self:fail_(callback,"closed")
    end
    local entry,matchedKey=self:findRemote_(cfg,key)
    if entry then return self:applyRemote_(entry,matchedKey,deferCommit,callback) end
    return self:taptap_(code,deferCommit,callback)
   end)
   if not fine then
    print("[RedeemKit] 远程兑换处理出错："..tostring(perr))
    self:fail_(callback,"other",tostring(perr))
   end
  end
  self.pending_={
   elapsed=0,
   startedAt=self:clockNow_(),
   timeoutSec=math.max(1,(tonumber(self.timeoutMs) or 10000)/1000),
   onTimeout=function() onRemote(false,nil,"timeout") end,
  }
  local callOk,callErr=pcall(self.remote,onRemote)
  if not callOk then onRemote(false,nil,tostring(callErr)) end
  return
 end
 return self:taptap_(code,deferCommit,callback)
end

-- 兑换一个码。callback(true,{activityId,items={{name,number,q}}}) 或 callback(false,{code,message})，只回调一次。
-- 内置码当场发奖、不发请求；否则配了 remote 时先现拉远程配置核对（拉失败可走 remoteFallback 缓存）；仍未命中再交给 TapTap。
function RedeemKit:Redeem(code,callback)
 return self:redeemCore_(code,false,callback)
end

-- 通用奖品分发器：把 items（正数发放、负数扣减）路由给项目提供的 handlers，自动拼出给玩家看的中文摘要。
-- handlers：{ ["钻石"]=function(n,it) ... end, ..., default=function(name,n,q,it) ... end }
-- 命名处理函数返回非空字符串时用该文案，返回 nil/true 时按「名 ×N / 名 -N」自动拼装，返回 false 跳过；
-- default 返回非空字符串用该文案，返回 true 自动拼装，返回 nil/false 视为不认识并打印日志跳过。
function RedeemKit.Grant(items,handlers)
 handlers=handlers or {}
 local parts={}
 local function fmt(name,n) return n>0 and (name.." ×"..n) or (name.." "..n) end
 for _,it in ipairs(items or {}) do
  local name=it.name~=nil and tostring(it.name) or ""
  local raw=tonumber(it.number or it.num) or 0
  local n=raw>=0 and math.floor(raw) or math.ceil(raw)
  if name~="" and n~=0 then
   local fn=handlers[name]
   if type(fn)=="function" then
    local res=fn(n,it)
    if type(res)=="string" and res~="" then parts[#parts+1]=res
    elseif res~=false then parts[#parts+1]=fmt(name,n) end
   elseif type(handlers.default)=="function" then
    local res=handlers.default(name,n,it.q,it)
    if type(res)=="string" and res~="" then parts[#parts+1]=res
    elseif res==true then parts[#parts+1]=fmt(name,n)
    else print("[RedeemKit] 奖品名对不上，跳过："..name.." ×"..n) end
   else
    print("[RedeemKit] 奖品名对不上，跳过："..name.." ×"..n)
   end
  end
 end
 return #parts>0 and table.concat(parts,"、") or nil
end

-- 完整兑换闭环：校验 → 上下文核对（opts.guard，防切档串发）→ 发奖（opts.grant，可选返回 undo）→ 标记已领 → 存档（opts.save 失败自动回滚）→ 音效 → 提示 → 埋点 → 回调（opts.onDone 无论是否抛错都保证只执行一次）。
function RedeemKit:Execute(code,opts)
 opts=opts or {}
 local prefix=opts.successPrefix or "兑换成功："
 local emptyText=opts.emptyText or "这个礼包里没有能领的东西"
 local staleText=opts.staleText or "存档已切换，请重新兑换"
 local grantErrText=opts.grantErrorText or "发奖失败，请稍后重试"
 local saveErrText=opts.saveErrorText or "存档保存失败，请稍后重试"
 local function safeCall(fn,...)
  if type(fn)~="function" then return true,nil end
  local ok,a,b=pcall(fn,...)
  if not ok then print("[RedeemKit] Execute 回调出错："..tostring(a)) end
  return ok,a,b
 end
 self:redeemCore_(code,true,function(ok,res)
  local commit=res and res._commit
  local rollback=res and res._rollback
  if type(res)=="table" then res._commit=nil;res._rollback=nil end
  local finalOk,text=false,nil
  if ok then
   local pass=true
   if type(opts.guard)=="function" then
    local gok,gv=safeCall(opts.guard)
    pass=gok and gv~=false
   end
   if not pass then
    safeCall(opts.notice,staleText)
   elseif type(opts.grant)~="function" then
    safeCall(opts.notice,emptyText)
   else
    local gok,gtext,undo=safeCall(opts.grant,res.items,res)
    if not gok then
     safeCall(opts.notice,grantErrText)
    elseif type(gtext)~="string" or gtext=="" then
     if type(undo)=="function" then safeCall(undo) end
     safeCall(opts.notice,emptyText)
    else
     local committed,commitReason=true,nil
     if commit then committed,commitReason=commit() end
     if not committed then
      if type(undo)=="function" then safeCall(undo) end
      safeCall(opts.notice,commitReason=="duplicate" and self:message_(100025) or saveErrText)
     else
      local savedOk=true
      if type(opts.save)=="function" then
       local sok,sres=safeCall(opts.save)
       if not sok or sres==false then savedOk=false end
      end
      if not savedOk then
       if type(undo)=="function" then safeCall(undo) end
       if rollback then rollback() end
       safeCall(opts.notice,saveErrText)
      else
       finalOk=true
       text=gtext
       safeCall(opts.sfx)
       safeCall(opts.notice,prefix..text,opts.duration or 2.6)
       if type(opts.track)=="function" then
        safeCall(opts.track,res.activityId,text)
       elseif opts.track~=false then
        local tok,tk=pcall(require,"sumeru.toolkit.telemetrykit")
        if tok and type(tk)=="table" and type(tk.Redeem)=="function" then safeCall(tk.Redeem,res.activityId,text) end
       end
      end
     end
    end
   end
  else
   safeCall(opts.notice,res and res.message or self:message_("other"))
  end
  safeCall(opts.onDone,finalOk,text,res)
 end)
end

-- 一键项目标准工厂：自动接好 MetaKit 远程拉取/回退、EnvKit 开发测试账号与全局 cjson，各项目建兑换系统只需一行。
function RedeemKit.ForMeta(opts)
 opts=opts or {}
 local Meta=require("sumeru.toolkit.metakit")
 local remoteFetch,remoteFallback=Meta.RedeemRemote()
 local merged={}
 for k,v in pairs(opts) do merged[k]=v end
 if merged.remote==nil then merged.remote=remoteFetch end
 if merged.remoteFallback==nil then merged.remoteFallback=remoteFallback end
 if merged.json==nil then merged.json=globalJson() end
 if merged.userId==nil and Env.IsDev() then
  merged.userId=function() return RedeemKit.UserId() or "desktop-test" end
 end
 return RedeemKit.new(merged)
end

return RedeemKit
