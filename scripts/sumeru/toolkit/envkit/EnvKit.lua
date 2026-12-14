-- 运行环境：测试环境，还是玩家手里的正式版（手机 / 电脑）。整张表就是一个全局 Model：
-- 游戏在 main.lua 里 arch:RegisterModel("Env",require("sumeru.toolkit.envkit"))，之后 self:GetModel("Env") 和 require 拿到的是同一张表。
-- 测试环境只认两种来源：启动参数带 -sumeru_dev（框架的 play.ps1、shot.sh 会加），或代码里调 Enable（以后线上测试用）。
-- 不按平台猜（TapTap PC 版也是桌面平台），也不认 -tapcode_dir、-skip_login 这些引擎参数（宿主哪天改了就认错）。
-- 没有标识一律当正式版：认错的代价只是测试时看不了广告，不会白送玩家奖励。
local Env={}
Env.FLAG="-sumeru_dev"
Env.dev=false     -- 是不是测试环境
Env.source=nil    -- 怎么打开的："launch"（启动参数）、"override"（自检），或 Enable 传进来的来源
Env.features={}   -- 测试环境里单独关掉某个测试功能：Env.features.skipAds=false

local DESKTOP={Windows=true,Linux=true,Mac=true}
local MOBILE={Android=true,iOS=true,HarmonyOS=true}

local function launched()
 if type(GetArguments)~="function" then return false end
 for _,a in ipairs(GetArguments() or {}) do if a==Env.FLAG then return true end end
 return false
end
if launched() then Env.dev=true;Env.source="launch";print("[EnvKit] 测试环境（启动参数 "..Env.FLAG.."）") end

function Env.Platform() return GetPlatform() end
function Env.IsDesktop() return DESKTOP[GetPlatform()]==true end
function Env.IsMobile() return MOBILE[GetPlatform()]==true end

-- 测试环境：数据标成调试、兑换码用测试账号这类「是不是测试」的判断用它。
function Env.IsDev() return Env.dev end
-- 测试功能开关：测试环境里默认都开，Env.features[key]=false 单独关。
-- 框架用到的：skipAds（广告跳过，按看完发奖）。游戏自己的测试面板、秒升级等自己起名，比如 Env.Has("panel")。
function Env.Has(key) return Env.dev and Env.features[key]~=false end
-- 玩家在电脑上玩的正式版（TapTap PC）：没有广告。
function Env.IsPCRelease() return Env.IsDesktop() and not Env.dev end

-- 打开测试环境，source 写来源方便排查。以后线上测试（测试账号白名单、隐藏入口等）都走这里，别直接改 Env.dev。
function Env.Enable(source)
 Env.dev=true;Env.source=source or "code"
 print("[EnvKit] 测试环境已打开："..Env.source)
end
-- 自检用：true 当成测试环境，false 当成正式版，nil 恢复按启动参数判断。
function Env.Override(dev)
 if dev==nil then Env.dev=launched();Env.source=Env.dev and "launch" or nil
 else Env.dev=dev==true;Env.source="override" end
end

-- 用户 ID 统一成严格整数字符串（兼容整数浮点如 1272641527.0 与十进制数字串；不把十六进制如 "0x3e9" 转成数字，非整数小数如 123.6、NaN、非字符串/数字一律判非法返回空串）。
function Env.IdKey(v)
 if v==nil then return "" end
 if type(v)=="number" then
  if v~=v or v==math.huge or v==-math.huge or math.floor(v)~=v then return "" end
  local i=math.tointeger(v);if i then return tostring(i) end
  return string.format("%.0f",v)
 end
 if type(v)=="string" then
  v=v:match("^%s*(.-)%s*$")
  if v=="" then return "" end
  if v:match("^%-?%d+$") then return v end
  if v:match("^%-?%d+%.%d*$") or v:match("^%-?%d+%.?%d*[eE][%+%-]?%d+$") or v:match("^%-?%.%d+[eE]?[%+%-]?%d*$") then
   local n=tonumber(v)
   if n==nil or n~=n or n==math.huge or n==-math.huge or math.floor(n)~=n then return "" end
   local i=math.tointeger(n);if i then return tostring(i) end
   return string.format("%.0f",n)
  end
  return v
 end
 return ""
end

local function listHas(list,id)
 if type(list)~="table" or id=="" then return false end
 if list[id]==true then return true end
 for _,v in ipairs(list) do
  local k=Env.IdKey(v)
  if k~="" and k==id then return true end
 end
 return false
end

local DAY=86400
local function daysInMonth(y,m)
 if m==2 then return ((y%4==0 and y%100~=0) or y%400==0) and 29 or 28 end
 if m==4 or m==6 or m==9 or m==11 then return 30 end
 return 31
end

local function daysFromCivil(y,m,d)
 y=y-(m<=2 and 1 or 0)
 local era=math.floor(y/400)
 local yoe=y-era*400
 local doy=math.floor((153*(m+(m>2 and -3 or 9))+2)/5)+d-1
 local doe=yoe*365+math.floor(yoe/4)-math.floor(yoe/100)+doy
 return era*146097+doe-719468
end

-- 严格解析过期时间：支持正数秒级时间戳、真实存在的公历 YYYY-MM-DD（含 tz 时区当天 23:59:59）或 YYYY-MM-DD HH:MM:SS（单个空格或 T 分隔）；
-- 任何空串、双分隔符、非法日期（如 2026-02-31、25:00:00）或畸形值一律返回 nil，由调用方按 fail-closed 拒绝。
function Env.ParseExpire(v,tz)
 if type(v)=="number" then
  if v~=v or v==math.huge or v==-math.huge or v<=0 then return nil end
  return math.floor(v)
 end
 if type(v)~="string" then return nil end
 local s=v:match("^%s*(.-)%s*$")
 local y,m,d,H,M,S=s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)$")
 if y then
  y,m,d,H,M,S=tonumber(y),tonumber(m),tonumber(d),tonumber(H),tonumber(M),tonumber(S)
  if y<1970 or y>2999 or m<1 or m>12 or d<1 or d>daysInMonth(y,m) or H>23 or M>59 or S>59 then return nil end
  return daysFromCivil(y,m,d)*DAY+H*3600+M*60+S-(tz or 8)*3600
 end
 y,m,d=s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
 if y then
  y,m,d=tonumber(y),tonumber(m),tonumber(d)
  if y<1970 or y>2999 or m<1 or m>12 or d<1 or d>daysInMonth(y,m) then return nil end
  return daysFromCivil(y,m,d)*DAY+DAY-(tz or 8)*3600-1
 end
 return nil
end

local function serverNow(opts)
 if type(opts)=="table" and type(opts.now)=="number" then return math.floor(opts.now) end
 if type(opts)=="table" and type(opts.now)=="function" then
  local ok,t=pcall(opts.now);if ok and type(t)=="number" and t>0 then return math.floor(t) end
 end
 local ok,t=pcall(function() return common and common.get_server_time and common.get_server_time() end)
 if ok and type(t)=="number" and t>1000000000 then return math.floor(t) end
 return os.time()
end

local function findUserRule(users,id)
 if type(users)~="table" or id=="" then return nil end
 if users[id]~=nil then return users[id] end
 for k,v in pairs(users) do
  local nk=Env.IdKey(k)
  if nk~="" and nk==id then return v end
 end
 return nil
end

local function isRemoteAuthDoc(cfg)
 if type(cfg)~="table" or cfg[1]~=nil then return false end
 return cfg.debug~=nil or cfg.admins~=nil or cfg.disabledAdmins~=nil or cfg.codes~=nil or cfg.hashes~=nil or cfg.redeem~=nil or cfg.redeemEnabled~=nil
end

-- 管理员/调试权限双重核验（身份核验 + 状态核验，fail-closed，不动 Env.dev，不影响线上广告与正式数据）：
--  1. 本地开发模式（-sumeru_dev 且 Env.Has(feature)）：始终放行（"dev"），不受远端总闸锁死；
--  2. opts.requireRemote==true（正式服默认）：必须持有新鲜且结构合法的远程配置对象，未拉取/超时/过期/结构不合法一律拒绝（"remote_unverified"）；
--  3. 全局状态总闸：remoteCfg.debug.enabled==false 全服熔断（"global_off"），非布尔畸形值同样拒绝（"invalid_config"）；
--  4. 单用户双重核验：先查旧 disabledAdmins，再查 remoteCfg.debug.users[uid]（表规则必须显式 enabled==true，严格校验 expire 与 flags）；
--  5. 未命中单用户规则时，再核对本地白名单 localAdmins（"local"）与旧 remoteCfg.admins（"remote"）。
-- 返回 ok(boolean), source("local"|"remote"|"dev"|nil), reason(string|nil), flags(table|nil)。
function Env.CheckAccess(uid,localAdmins,remoteCfg,opts)
 opts=opts or {}
 local feature=opts.feature or "panel"
 if Env.Has(feature) then return true,"dev",nil,nil end
 if opts.requireRemote==true and not isRemoteAuthDoc(remoteCfg) then
  return false,nil,"remote_unverified",nil
 end
 local dbg=nil
 if type(remoteCfg)=="table" and remoteCfg.debug~=nil then
  if type(remoteCfg.debug)~="table" then return false,nil,"invalid_config",nil end
  dbg=remoteCfg.debug
  if dbg.enabled~=nil and type(dbg.enabled)~="boolean" then return false,nil,"invalid_config",nil end
  if dbg.enabled==false then return false,nil,"global_off",nil end
  if dbg.users~=nil and type(dbg.users)~="table" then return false,nil,"invalid_config",nil end
 end
 local id=Env.IdKey(uid)
 if id=="" then return false,nil,"no_user",nil end
 if type(remoteCfg)=="table" and listHas(remoteCfg.disabledAdmins,id) then return false,nil,"disabled",nil end
 local rule=dbg and findUserRule(dbg.users,id)
 if rule~=nil then
  if rule==false then return false,nil,"user_off",nil end
  if rule==true then return true,"remote",nil,nil end
  if type(rule)=="table" then
   if rule.enabled==false then return false,nil,"user_off",rule.flags end
   if rule.enabled~=true then return false,nil,"invalid_rule",rule.flags end
   if rule.expire~=nil then
    local exp=Env.ParseExpire(rule.expire,opts.tz or 8)
    if not exp then return false,nil,"invalid_expire",rule.flags end
    if serverNow(opts)>exp then return false,nil,"expired",rule.flags end
   end
   if rule.flags~=nil then
    if type(rule.flags)~="table" then return false,nil,"invalid_rule",nil end
    local fv=rule.flags[feature]
    if fv~=nil and type(fv)~="boolean" then return false,nil,"invalid_rule",rule.flags end
    if fv==false then return false,nil,"flag_off",rule.flags end
   end
   return true,"remote",nil,rule.flags
  end
  return false,nil,"invalid_rule",nil
 end
 if listHas(localAdmins,id) then return true,"local",nil,nil end
 if type(remoteCfg)=="table" and listHas(remoteCfg.admins,id) then return true,"remote",nil,nil end
 return false,nil,"not_admin",nil
end

function Env.AdminSource(uid,localAdmins,remoteCfg,opts)
 return Env.CheckAccess(uid,localAdmins,remoteCfg,opts)
end

function Env.IsAdmin(uid,localAdmins,remoteCfg,opts)
 local ok=Env.CheckAccess(uid,localAdmins,remoteCfg,opts)
 return ok==true
end

function Env.HasAccess(feature,uid,localAdmins,remoteCfg,opts)
 local o={};for k,v in pairs(opts or {}) do o[k]=v end;o.feature=feature
 local ok=Env.CheckAccess(uid,localAdmins,remoteCfg,o)
 return ok==true
end

return Env
