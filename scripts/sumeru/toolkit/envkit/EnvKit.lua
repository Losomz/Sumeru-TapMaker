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

-- 用户 ID 统一成整数字符串（兼容浮点/整数/字符串，避免 1.2e+09 对不上号）。
function Env.IdKey(v)
 if v==nil then return "" end
 if type(v)=="string" then
  v=v:match("^%s*(.-)%s*$")
  if v:match("^%-?%d+$") then return v end
  local n=tonumber(v);if n and v:match("^%-?[%d%.eE%+]+$") then return Env.IdKey(n) end
  return v
 end
 if type(v)=="number" then
  local i=math.tointeger(v);if i then return tostring(i) end
  if v~=v or v==math.huge or v==-math.huge then return tostring(v) end
  return string.format("%.0f",v)
 end
 return tostring(v)
end

local function listHas(list,id)
 if type(list)~="table" or id=="" then return false end
 if list[id]==true then return true end
 for _,v in ipairs(list) do if Env.IdKey(v)==id then return true end end
 return false
end

local DAY=86400
local function daysFromCivil(y,m,d)
 y=y-(m<=2 and 1 or 0)
 local era=math.floor(y/400)
 local yoe=y-era*400
 local doy=math.floor((153*(m+(m>2 and -3 or 9))+2)/5)+d-1
 local doe=yoe*365+math.floor(yoe/4)-math.floor(yoe/100)+doy
 return era*146097+doe-719468
end

local function parseExpire(v,tz)
 if type(v)=="number" then return v end
 if type(v)~="string" then return nil end
 local s=v:match("^%s*(.-)%s*$")
 local y,m,d,H,M,S=s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T%s]+(%d%d):(%d%d):(%d%d)$")
 if y then
  return daysFromCivil(tonumber(y),tonumber(m),tonumber(d))*DAY+tonumber(H)*3600+tonumber(M)*60+tonumber(S)-(tz or 8)*3600
 end
 y,m,d=s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
 if y then
  return daysFromCivil(tonumber(y),tonumber(m),tonumber(d))*DAY+DAY-(tz or 8)*3600-1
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
 for k,v in pairs(users) do if Env.IdKey(k)==id then return v end end
 return nil
end

-- 管理员/调试权限双重核验（身份核验 + 状态核验，不动 Env.dev，不影响线上广告与正式数据）：
--  1. 本地开发模式（-sumeru_dev 且 Env.Has(feature)）：始终放行（"dev"），不受远端总闸锁死；
--  2. 全局状态总闸：remoteCfg.debug.enabled == false 时全服熔断，连本地白名单也一律关闭（reason="global_off"）；
--  3. 单用户双重核验：先查旧 disabledAdmins，再查 remoteCfg.debug.users[uid]（enabled 开关可随时开/关并覆盖本地白名单，支持 expire 与 flags[feature]）；
--  4. 兜底本地白名单 localAdmins（"local"）与旧 remoteCfg.admins（"remote"）。
-- 返回 ok(boolean), source("local"|"remote"|"dev"|nil), reason(string|nil), flags(table|nil)。
function Env.CheckAccess(uid,localAdmins,remoteCfg,opts)
 opts=opts or {}
 local feature=opts.feature or "panel"
 if Env.Has(feature) then return true,"dev",nil,nil end
 local dbg=type(remoteCfg)=="table" and type(remoteCfg.debug)=="table" and remoteCfg.debug or nil
 if dbg and dbg.enabled==false then return false,nil,"global_off",nil end
 local id=Env.IdKey(uid)
 if id=="" then return false,nil,"no_user",nil end
 if type(remoteCfg)=="table" and listHas(remoteCfg.disabledAdmins,id) then return false,nil,"disabled",nil end
 local rule=dbg and findUserRule(dbg.users,id)
 if rule~=nil then
  if rule==false then return false,nil,"user_off",nil end
  if type(rule)=="table" then
   if rule.enabled==false then return false,nil,"user_off",rule.flags end
   if rule.expire~=nil and rule.expire~="" then
    local exp=parseExpire(rule.expire,opts.tz or 8)
    if exp and serverNow(opts)>exp then return false,nil,"expired",rule.flags end
   end
   if type(rule.flags)=="table" and rule.flags[feature]==false then return false,nil,"flag_off",rule.flags end
   return true,"remote",nil,rule.flags
  end
  if rule==true then return true,"remote",nil,nil end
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
