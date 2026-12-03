-- 图片显存预算。UI 库的 ImageCache 和项目自建的 nanovg 图片缓存都是“看过就一直留着”，
-- 换场景、换房子越多占得越多，手机上玩久了会先卡、再被系统杀掉。装上以后：
--   * 每次取图记下这一帧用过它。UI 控件每帧按路径取图、不留句柄，释放后下次取会自动重新加载；
--   * 总量超过预算时，把最久没画过、且至少 IDLE_FRAMES 帧没用过的图删掉，删到预算的 TRIM_TO；
--   * 这几帧还在画的图一律不删：画面需要多少就占多少，预算只管“看过、但已经不在画面上的”。
-- 项目自建的图片缓存改用 ImageBudget.Image(path,flags) 取图，同样记账、同样会被释放；拿到的句柄只在当帧用，别存起来。
-- 日志：每 LOG_SECONDS 秒打一行 [ImageBudget] 现状（张数、MB、Lua 内存），释放时也打一行，方便从玩家反馈日志里看内存曲线。
local Cache=require("urhox-libs/UI/Core/ImageCache")
local MB=1048576
---@class SumeruImageEntry
---@field key string
---@field path string
---@field handle integer
---@field bytes integer
---@field used integer 最后一次取图的帧号
---@field own boolean 自建缓存（ImageBudget.Image）的图；否则是 UI 库 ImageCache 的
local B={}
B.IDLE_FRAMES=120
B.CHECK_FRAMES=30
B.TRIM_TO=0.85
B.LOG_SECONDS=300

local installed,budget=false,160*MB
---@type table<string,SumeruImageEntry>
local entries={}
local total,count=0,0
local lastCheck,lastLog=0,-1
local rawGet,rawRelease,rawClear

local function frame() return time and time:GetFrameNumber() or 0 end
local function seconds() return time and time:GetElapsedTime() or 0 end

local function add(key,path,handle,bytes,own)
 local old=entries[key]
 if old then total=total-old.bytes else count=count+1 end
 local e={key=key,path=path,handle=handle,bytes=bytes,used=frame(),own=own}
 entries[key]=e;total=total+bytes
 return e
end

local function drop(key)
 local e=entries[key];if not e then return end
 entries[key]=nil;total=total-e.bytes;count=count-1
end

---@param e SumeruImageEntry
local function release(e)
 drop(e.key)
 if e.own then
  local vg=Cache.GetContext()
  if vg and e.handle>0 then nvgDeleteImage(vg,e.handle) end
 else
  rawRelease(e.path)
 end
end

local function log(tag)
 print(string.format("[ImageBudget] %s 图片 %d 张 %.1f MB（预算 %.0f MB）Lua %.1f MB",tag,count,total/MB,budget/MB,collectgarbage("count")/1024))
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

--- 自建缓存取图：按 (path,flags) 缓存，计入预算，超了会被释放，下次取再加载。只在 NanoVG 绘制里、当帧使用返回的句柄。
---@param path string?
---@param flags integer?
---@return integer
function B.Image(path,flags)
 if not path or path=="" then return 0 end
 local vg=Cache.GetContext();if not vg then return 0 end
 flags=flags or 0
 local key=flags.."|"..path
 local e=entries[key]
 if not e then
  local handle=nvgCreateImage(vg,path,flags) or 0
  local bytes=0
  if handle>0 then
   local w,h=nvgImageSize(vg,handle)
   bytes=(w or 0)*(h or 0)*4
   if (flags&NVG_IMAGE_GENERATE_MIPMAPS)~=0 then bytes=bytes*4//3 end
  end
  e=add(key,path,handle,bytes,true)
 end
 e.used=frame()
 if installed then check() end
 return e.handle
end

--- 包住 UI 库的 ImageCache（Get / Release / Clear），开始按预算管理。可重复调用，只改预算。
---@param budgetMB number? 默认 160
function B.Install(budgetMB)
 budget=(budgetMB or 160)*MB
 if installed then return end
 installed=true
 rawGet,rawRelease,rawClear=Cache.Get,Cache.Release,Cache.Clear
 Cache.Get=function(path)
  local handle=rawGet(path)
  if handle and handle>0 then
   local e=entries[path]
   if not e or e.handle~=handle then
    local w,h=Cache.GetSize(path)
    e=add(path,path,handle,(w or 0)*(h or 0)*4,false)
   end
   e.used=frame()
   check()
  end
  return handle
 end
 Cache.Release=function(path) drop(path);rawRelease(path) end
 -- UI 关闭时清空整个 nanovg 上下文：自建的图跟着作废，账一起清
 Cache.Clear=function()
  local vg=Cache.GetContext()
  for key,e in pairs(entries) do
   if e.own and vg and e.handle>0 then nvgDeleteImage(vg,e.handle) end
   entries[key]=nil
  end
  total,count=0,0
  rawClear()
 end
end

--- 现状：张数、字节、预算字节
---@return {count:integer,bytes:integer,budget:integer}
function B.Stats() return {count=count,bytes=total,budget=budget} end

return B
