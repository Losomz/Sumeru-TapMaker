-- 图片显存预算。UI 库的 ImageCache 和项目自建的 nanovg 图片缓存都是“看过就一直留着”，
-- 换场景、换房子越多占得越多，手机上玩久了会先卡、再被系统杀掉。装上以后：
--   * 每次取图记下这一帧用过它。UI 控件每帧按路径取图、不留句柄，释放后下次取会自动重新加载；
--   * 总量超过预算时，把最久没画过、且至少 IDLE_FRAMES 帧没用过的图删掉，删到预算的 TRIM_TO；
--   * 这几帧还在画的图一律不删：画面需要多少就占多少，预算只管“看过、但已经不在画面上的”。
-- 项目自建的图片缓存改用 ImageBudget.Image(path,flags) 取图，同样记账、同样会被释放；拿到的句柄只在当帧用，别存起来。
-- 日志：每 LOG_SECONDS 秒打一行 [ImageBudget] 现状（张数、MB、Lua 内存），释放时也打一行，方便从玩家反馈日志里看内存曲线。
-- 边玩边下：文件还没下到本地时 nvgCreateImage 会拿引擎的白色占位建图，存进缓存后真图下完也换不回来（玩家看到白图）。
--   所以建图前先问 B.backend.exists：不在本地就这帧返回 0（不画）、发下载，等真正落盘后再建；下载失败隔 RETRY_FRAMES 帧再试。
--   UI 库 ImageCache 与自建 ImageBudget.Image 统一收口到同一张句柄表：同一路径在标准采样下复用唯一句柄，避免双 flags 槽位冲突。
--   测试、本机模拟慢下载用 B.UseBackend 换掉 backend。
local Cache=require("urhox-libs/UI/Core/ImageCache")
local MB=1048576
local MIP=NVG_IMAGE_GENERATE_MIPMAPS or 1
---@class SumeruImageEntry
---@field key string
---@field path string
---@field flags integer
---@field handle integer
---@field width integer
---@field height integer
---@field bytes integer
---@field used integer 最后一次取图的帧号
local B={}
B.IDLE_FRAMES=120
B.CHECK_FRAMES=30
B.TRIM_TO=0.85
B.LOG_SECONDS=300
B.SETTLE_FRAMES=2   -- 下完等几帧再建图，让文件系统与引擎索引先稳定
B.RETRY_FRAMES=180  -- 下载失败或回调后迟迟未落盘时，隔多少帧再试
B.LOG_TRIES=3       -- 同一张图前几次下载打日志，再往后不打

---@class SumeruImageBackend
---@field exists fun(path:string):boolean 文件在不在本地（不触发下载）
---@field download fun(path:string,onDone:fun(ok:boolean)) 下载一个文件，下完回调

---@type SumeruImageBackend
local REAL={
 exists=function(path) return cache:Exists(path) end,
 download=function(path,onDone) cache:DownloadResource(path,function(ok) onDone(ok==true) end) end,
}
---@type SumeruImageBackend
B.backend=REAL

---@class SumeruImageWait
---@field state string loading 下载中 / done 下完 / failed 下载失败
---@field at integer 进入这个状态的帧号
---@field tries integer 第几次下载

local installed,budget=false,160*MB
---@type table<string,SumeruImageEntry>
local entries={}
local total,count=0,0
local lastCheck,lastLog=0,-1
---@type table<string,SumeruImageWait>
local waiting={}
---@type table<string,boolean>
local isLocal={}
local rawRelease,rawClear
local created, evicted = 0, 0

local function frame() return time and time:GetFrameNumber() or 0 end
local function seconds() return time and time:GetElapsedTime() or 0 end

local function add(path,flags,handle,width,height,bytes)
 created = created + 1
 local old=entries[path]
 if old then total=total-old.bytes else count=count+1 end
 local e={key=path,path=path,flags=flags,handle=handle,width=width,height=height,bytes=bytes,used=frame()}
 entries[path]=e;total=total+bytes
 return e
end

local function drop(path)
 local e=entries[path];if not e then return end
 entries[path]=nil;total=total-e.bytes;count=count-1
end

---@param e SumeruImageEntry
local function release(e)
 drop(e.path)
 local vg=Cache.GetContext()
 if vg and e.handle>0 then nvgDeleteImage(vg,e.handle) end
end

local function log(tag)
 print(string.format("[ImageBudget] %s 图片 %d 张 %.1f MB（预算 %.0f MB）Lua %.1f MB",tag,count,total/MB,budget/MB,collectgarbage("count")/1024))
end

---@param path string
---@param tries integer
local function request(path,tries)
 ---@type SumeruImageWait
 local w={state="loading",at=frame(),tries=tries}
 waiting[path]=w
 local logAttempt = tries<=B.LOG_TRIES
 if logAttempt then print(string.format("[ImageBudget] 图还没下到本地，先不画、去下（第 %d 次）：%s",tries,path)) end
 B.backend.download(path,function(ok)
  if waiting[path]~=w then return end
  w.state=ok and "done" or "failed";w.at=frame()
  if logAttempt and not ok then print("[ImageBudget] 下载失败，稍后再试："..path) end
 end)
end

--- 文件真正在本地落盘后才允许建图；不在就发下载（同一张只发一次，失败隔一会儿再发），返回 false
---@param path string
---@return boolean
local function fileReady(path)
 if isLocal[path] then return true end
 local w=waiting[path] ---@type SumeruImageWait?
 if w then
  if w.state=="loading" then return false end
  if w.state=="failed" and frame()-w.at<B.RETRY_FRAMES then return false end
  if w.state=="done" and frame()-w.at<B.SETTLE_FRAMES then return false end
 end
 if B.backend.exists(path) then
  isLocal[path]=true;waiting[path]=nil
  return true
 end
 -- 下载回调早于文件系统 exists 可见时继续按帧等落盘，绝不提前调 nvgCreateImage 建出白色占位图；超时未落盘则重下
 if w and w.state=="done" and frame()-w.at<B.RETRY_FRAMES then return false end
 request(path,(w and w.tries or 0)+1)
 return false
end

--- 超预算时按最后使用帧从旧到新删，删到 TRIM_TO × 预算或删完空闲的图为止。返回删了几张、多少字节。
---@return integer,integer
function B.Trim()
 local f=frame()
 if total<=budget then return 0,0 end
 local idle={}
 for _,e in pairs(entries) do if f-e.used>=B.IDLE_FRAMES then idle[#idle+1]=e end end
 table.sort(idle,function(a,b) return a.used<b.used end)
 local goal,n,bytes=budget*B.TRIM_TO,0,0
 for _,e in ipairs(idle) do
  if total<=goal then break end
  release(e);n=n+1;bytes=bytes+e.bytes
 end
 evicted = evicted + n
 if n>0 then log(string.format("释放 %d 张 %.1f MB，现在",n,bytes/MB)) end
 return n,bytes
end

-- 取图时顺带检查：每 CHECK_FRAMES 帧看一次预算，每 LOG_SECONDS 秒打一行现状。删的都是很多帧没画过的图，当帧排队的绘制不会用到它们。
local function check()
 local f=frame()
 if f-lastCheck<B.CHECK_FRAMES then return end
 lastCheck=f
 local s=seconds()
 if lastLog<0 or s-lastLog>=B.LOG_SECONDS then lastLog=s;log("现状") end
 B.Trim()
end

--- 统一纹理缓存取图：同一 path 全局只维护唯一句柄（引擎底层按路径复用无引用计数句柄，多槽并存会在单侧释放时把在用句柄变成白块）。
--- 只在 NanoVG 绘制里、当帧使用返回的句柄；文件还没下到本地时返回 0（这帧别画），落盘以后再取就有了。
---@param path string?
---@param flags integer?
---@return integer
function B.Image(path,flags)
 if not path or path=="" then return 0 end
 local vg=Cache.GetContext();if not vg then return 0 end
 flags=flags or 0
 local e=entries[path]
 -- 先前由 UI 按 flags=0 建过图、随后舞台需要带 mipmap（或显式扩展 flags）时，先删旧句柄再按新 flags 重建唯一句柄
 if e and (flags&~e.flags)~=0 then
  release(e)
  e=nil
 end
 if not e then
  if not fileReady(path) then return 0 end
  local handle=nvgCreateImage(vg,path,flags) or 0
  local w,h=0,0
  if handle>0 then w,h=nvgImageSize(vg,handle) end
  if handle<=0 or (w or 0)<=0 or (h or 0)<=0 then
   if handle>0 then nvgDeleteImage(vg,handle) end
   return 0
  end
  local bytes=w*h*4
  if (flags&MIP)~=0 then bytes=bytes*4//3 end
  e=add(path,flags,handle,w,h,bytes)
 end
 e.used=frame()
 if installed then check() end
 return e.handle
end

--- 包住 UI 库的 ImageCache（Get / GetSize / IsLoaded / Release / Clear），与 B.Image 统一收口到同一张表按预算管理。可重复调用，只改预算。
---@param budgetMB number? 默认 160
function B.Install(budgetMB)
 budget=(budgetMB or 160)*MB
 if installed then return end
 installed=true
 rawRelease,rawClear=Cache.Release,Cache.Clear
 Cache.Get=function(path)
  return B.Image(path,0)
 end
 Cache.GetSize=function(path)
  local e=path and entries[path] or nil
  if not e then return 0,0 end
  local vg=Cache.GetContext()
  if vg and e.handle>0 then
   local w,h=nvgImageSize(vg,e.handle)
   if w and w>0 and h and h>0 then e.width,e.height=w,h end
  end
  return e.width,e.height
 end
 Cache.IsLoaded=function(path)
  local e=path and entries[path] or nil
  return e~=nil and e.handle>0
 end
 Cache.Release=function(path)
  if not path or path=="" then return end
  local e=entries[path]
  if e then release(e) end
  if rawRelease then rawRelease(path) end
 end
 -- UI 关闭时清空整个 nanovg 上下文：统一释放全部句柄并清账
 Cache.Clear=function()
  local vg=Cache.GetContext()
  for path,e in pairs(entries) do
   if vg and e.handle>0 then nvgDeleteImage(vg,e.handle) end
   entries[path]=nil
  end
  total,count=0,0
  waiting,isLocal={},{}
  if rawClear then rawClear() end
 end
end

--- 换下载后端（测试、本机模拟慢下载）；不传换回引擎的。正在等的、确认在本地的记录一起清掉
---@param backend SumeruImageBackend?
function B.UseBackend(backend)
 B.backend=backend or REAL
 waiting,isLocal={},{}
end

--- 正在等待的阶段：loading / done / failed。就绪时返回 nil。
---@param path string
---@return string?
function B.Waiting(path)
 local w=waiting[path] ---@type SumeruImageWait?
 return w and w.state or nil
end

--- 现状：张数、字节、预算字节、在等下载的张数
---@return {count:integer,bytes:integer,budget:integer,waiting:integer,created:integer,evicted:integer}
function B.Stats()
 local n=0
 for _ in pairs(waiting) do n=n+1 end
 return {count=count,bytes=total,budget=budget,waiting=n,created=created,evicted=evicted}
end

return B
