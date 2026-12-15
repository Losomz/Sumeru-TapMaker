# 新项目接入指南：统一元数据、远程 CDK 与内置调试面板

本指南面向所有基于 `Sumeru-TapMaker` 的新老项目：把**版本号、存档版本、远程兑换码（长期/短期/私发哈希/正负扣减）、通用设置页逻辑、身份+状态双重核验的零皮肤调试面板**全部收口到框架，新项目只需按下面 4 步接好映射即可复用。

---

## 第 1 步：声明唯一元数据（`AppMeta.lua`）

在项目里新建固定文件 `scripts/game/config/AppMeta.lua`（`dev/sumeru/release/release.js` 默认自动认它更新包版本号，行首正则匹配，无需再手写正则）：

```lua
-- scripts/game/config/AppMeta.lua
return {
 name="我的游戏",
 version="1.0.1",                 -- 唯一包版本号（release.js / TelemetryKit / 设置页 / 调试面板全读它）
 saveVersion=1,                   -- 唯一存档结构版本号（SaveKit / CloudSync / 调试面板全读它）
 saveKey="my-game.json",          -- 本地存档文件名（上线后勿改）
 cloudKey="save",                 -- 云存档 key（上线后勿改）
 admins={"你的小游戏SCE账号ID"}, -- 项目本地默认管理员白名单（用引擎 GetUserId / 设置页显示的 ID，不是 TapTap 社区主页 ID；不要写进框架）
 remoteFile="redeem.json",        -- GameAlgo 远程配置文件名
}
```

在 `scripts/main.lua` 启动最开头初始化并注册为全局 Model `"Meta"`（与 `"Env"` 同级），并在启动阶段初始化 `TelemetryKit`（必须在存档、界面、广告之前）：

```lua
local Env=require("sumeru.toolkit.envkit")
local Meta=require("sumeru.toolkit.metakit")
local TelemetryKit=require("sumeru.toolkit.telemetrykit")
local AppMeta=require("game.config.AppMeta")

Meta.Setup(AppMeta)
graphics.windowTitle=Meta.name
-- 新项目直接初始化 TelemetryKit（appVersion 省略时自动读 Meta.version）：
TelemetryKit.Init({baseUrl="https://game-algo-sdk.dictapis.cn",gameKey="ga_live_xxx",isDebug=Env.IsDev()})
-- 架构建好后注册全局 Model（arch 为 Sumeru.Architecture.MakeArchitecture 实例）：
arch:RegisterModel("Env",Env)
arch:RegisterModel("Meta",Meta)
```

> 说明：
> - 自定义 `remoteFile` 时，本机台账需用 `node dev/sumeru/gamealgo/redeem.js init --file <文件名>` 保持一致；`release.js` 的自动发现要求项目已建 `dev/release.json` 与已绑定的 `.project/project.json`；
> - 使用框架标准 `TelemetryKit.Init` 的新项目，`Meta.Setup(AppMeta)` 会自动桥接 `TelemetryKit.FetchConfigFile` / `GetConfigFile` / `Ready`，无需额外配置；
> - 如果老项目已有自建 `Telemetry.lua`，请在 SDK `GameAlgo.Init(...)` 成功之后调用一次 `TelemetryKit.UseSdk(GA, cfg)` 即可接入同一套远程配置与 `_redeem` 埋点；
> - 存档 Schema 中，`player.redeemed` 必须用 `SaveKit.map(false)`（或混入 `Meta.PlayerSchema()`），不能用普通空表 `{}`（否则 `SaveKit` 编解码会丢动态键）；`sync = CloudSync.Schema()` 位于存档根级（`root.sync`）。

---

## 第 2 步：接入远程 CDK（只需写一份本游戏物品映射）

不同游戏的货币、背包和装备结构各不相同，所以框架包办 90% 的校验、发奖路由、文案拼装、原子回滚、存档、提示与埋点，**项目只需写一份物品映射函数**（可选返回第二个值 `undo`，存档写盘失败时自动回滚）：

```lua
-- scripts/game/systems/Redeem.lua
local RedeemKit=require("sumeru.toolkit.redeemkit")
local Redeem={}
local ABSENT={}

function Redeem.Grant(p,items)
 local prevD,prevG=p.diamond,p.gold
 local prevItems={}
 local function undo()
  p.diamond,p.gold=prevD,prevG
  for id,old in pairs(prevItems) do
   if old==ABSENT then p.items[id]=nil else p.items[id]=old end
  end
 end
 local ok,text=pcall(RedeemKit.Grant,items,{
  ["钻石"]=function(n) p.diamond=math.max(0,p.diamond+n) end,
  ["金币"]=function(n) p.gold=math.max(0,p.gold+n);return n>0 and (n.." 金币") or ("金币 "..n) end,
  default=function(name,n,q)
   local id=lookupItemId(name)    -- 按本游戏物品表把中文显示名映成道具 ID
   if not id then return false end
   if prevItems[id]==nil then
    local cur=p.items[id]
    prevItems[id]=cur==nil and ABSENT or cur
   end
   addItem(p,id,n,q)              -- 支持正数发放、负数扣减（保底到 0）与可选品质 q
   return true
  end,
 })
 if not ok then undo();error(text,0) end
 if not text then return nil end
 return text,undo
end

return Redeem
```

在 `App` 中用**一键工厂 + 完整闭环**接入（`guard` 防止异步兑换在途时因云存档/清档切换而串发到新档；`save` 返回写盘结果，失败时框架调用 `undo` 回滚资产并撤销已领标记——若业务未返回 `undo`，框架只能回滚已领标记，无法撤销业务自己改过的资产；`App:Update(dt)` 顺带推进 `self.redeem:Update(dt)` 超时保护）：

```lua
local RedeemKit=require("sumeru.toolkit.redeemkit")
local Redeem=require("game.systems.Redeem")

function App:InitRedeem()
 self.saveGen=0
 self.redeem=RedeemKit.ForMeta({clientId="",codes={},redeemed=function() return self.p.redeemed end})
end

-- 每次切换存档（云存档覆盖 / 清档重建）务必递增 saveGen，拦截在途异步兑换
function App:OnSaveSwapped(newPlayer)
 self.saveGen=(self.saveGen or 0)+1
 self.p=newPlayer
end

-- 触发兑换（自动核验 → 切档保护 → 发奖 → 标记已领 → 存档（失败回滚）→ 音效 → 提示 → TelemetryKit.Redeem 上报 _redeem）
function App:Redeem(code,onDone)
 local targetP,targetGen=self.p,self.saveGen
 self.redeem:Execute(code,{
  guard=function() return self.p==targetP and self.saveGen==targetGen end,
  grant=function(items) return Redeem.Grant(targetP,items) end,
  save=function() return self:Save() end,
  sfx=function() self:Sfx("popup") end,
  notice=function(text,dur) self:Notice(text,dur) end,
  onDone=function(ok) self.dirty=true;if onDone then onDone(ok) end end,
 })
end
```

---

## 第 3 步：设置页接入 `SettingsKit`（外观归游戏，逻辑归框架）

项目按自己的美术规范画 `assets/game/ui/panels/settings/settings.ui.json`（顶部标题包一层可点击容器 `title-box`，右上角避让 TapTap 宿主胶囊；底部放版本号 `Label` 和可点击复制的玩家游戏内 ID 行 `uid-box` / `uid`），控制器把控件交给 `SettingsKit.Bind`：

> **关于账号 ID 的重要说明**：TapTap 制造底层使用 SCE 小游戏账号体系，引擎 `GetUserId()` / `clientCloud.userId` 返回的**游戏内 ID**与玩家 TapTap 社区主页 ID、Maker 后台 Web 预览 ID 均不同（但同一玩家在手机与 PC 正式版互通一致）。配置 `AppMeta.admins` 或给玩家发放 `--uid` 限号补偿码时，**务必使用游戏设置页里显示的玩家游戏内 ID**（点击即可复制），不要使用 TapTap 社区/论坛里的公开 ID。

```lua
local SettingsKit=require("sumeru.toolkit.settingskit")

function Settings:Show()
 local app=self.app
 self.kit=SettingsKit.Bind({
  ui=app.ui,
  notice=function(text,dur) app:Notice(text,dur) end,
  sfx=function() app:Sfx("click") end,
  wrap=function(fn) app:Action(fn) end,
  title=self.titleBox,       -- 管理员 3 秒总窗口内连点 5 次弹内置调试面板；普通玩家完全静默
  version=self.ver,          -- 自动写入暗号：普通「游戏名 · v1.0.1」/ 有权限「游戏名 · V1.0.1」
  uid={label=self.uid,button=self.uidCopy,prefix="玩家 ID："}, -- 展示玩家游戏内 ID（RedeemKit.UserId），配独立复制按钮一键复制
  toggles={state=function() return app.p.settings end,items={{key="music",widget=self.music},{key="sfx",widget=self.sfx}},
   onChange=function() app:SyncAudio();app:Save() end},
  redeem={input=self.code,button=self.redeem,submit=function(code,done) app:Redeem(code,done) end},
  cloud={label=self.cloud,button=self.sync,status=function() return app.sync:Status() end,onSync=function() app:CloudSync() end},
  reset={button=self.reset,onReset=function()
   app:Confirm("清除存档","确定重新开始吗？","清除",function() app:ResetSave() end)
  end},
 })
end
function Settings:Refresh() if self.kit then self.kit:Refresh() end end
function Settings:Hide() if self.kit then self.kit:Unbind();self.kit=nil end end
```

---

## 第 4 步：内置零皮肤调试面板（0 行 UI 代码）

- `UIKit:Attach` 自动注册框架内置调试面板 `"sumeru-debug"`（纯色暗底、零项目图片依赖、横竖屏自适应 2 列 × 3 行紧凑网格，挂载于 `overlay` 宿主），项目**无需建任何 `debug.ui.json` 或注册面板**。
- `UIKit:Update(dt)` 会自动推进 `Meta.Update(dt)` / `TelemetryKit.Update(dt)` 独立超时保护与权限有效期检查；权限被撤或过期时当帧自动关闭并解绑点击。
- 后续按需加项目专属调试按钮，只需在业务初始化时注册（最多 6 个）：

```lua
local DebugPanel=require("sumeru.toolkit.uikit.debug.DebugPanel")
DebugPanel.AddAction("add_gold","金币 +10000",function(app) app.p.gold=app.p.gold+10000;app:Save() end)
```

---

## 身份 + 状态双重核验规则（Fail-Closed）

调试面板与远程兑换均采用「**身份核验 + 状态核验**」双重闸门，非法或缺失关键字段的配置一律按拒绝处理（fail-closed）；仅本地 `-sumeru_dev` 开发环境且 `Env.Has(feature)` 为真时允许离线放行（且不豁免远程兑换码总闸）：

1. **调试权限（`Meta.IsAdmin` / `Env.CheckAccess`）**：
   - **正式服新鲜度与单调收紧**：打开设置页时强制发起新一轮拉取并重验权限（重验中/离线/超时/过期一律隐藏入口）；建立正整数 `version` 下限后，低版本、缺失或非法版本号均不可放宽权限；迟到的 SDK 无序快照只做**单调收紧合并**（可关闭总闸、禁用账号/单码或收紧过期，绝不新增或恢复权限）；
   - 全局总闸 `debug.enabled == false` → 全服熔断（连本地白名单也关闭）；
   - 单用户 `debug.users[uid]` → 表规则必须显式 `enabled == true`（`false` 可保留身份记录并覆盖关闭本地白名单），严格校验真实公历 `expire`（北京时间含当天）与布尔 `flags`；
   - 未命中远程单用户规则时，在已核验的远程配置前提下再核对项目本地 `AppMeta.admins`。
   - **权限判定不动 `Env.dev`**，不会误跳过白名单账号的真机激励广告，也不改变正式数据口径。
2. **远程兑换码**：
   - 内置码先行（不受远程总闸影响）；未命中内置码时走远程配置；
   - 全局总闸 `redeem.enabled == false` → 暂停全部远程码兑换；若在途兑换被新一轮强制重验取代且新配置尚未确认生效，直接提示重试而不回退旧开启缓存；
   - 单条依次严格核验状态（`enabled`/`disabled`）、限定账号（可选 `uid`，禁止空表与非整数）、真实公历过期时间（`expire`，优先服务器时间）、本存档防重领（`p.redeemed[id]`，按小写归一化）；
   - 私发码线上仅存 `SHA-256` 哈希，默认生成不含明文码及前 5 位的独立随机活动 ID，`note` 备注仅留本机台账 `.gamealgo/redeem-ledger.json`（自动维护 `.gamealgo/.gitignore` 忽略该文件），推送时自动剥离。

---

## 日常运维命令（`dev/sumeru/gamealgo/redeem.js`）

```bash
# 0. 新项目首次初始化本机台账（防空目录误覆盖线上配置；自动生成 .gamealgo/.gitignore）
node dev/sumeru/gamealgo/redeem.js init

# 1. 公开长期码（不写 --expire） / 短期码（写 --expire YYYY-MM-DD）
node dev/sumeru/gamealgo/redeem.js add --code gift001 --items "钻石:100,强化石:5" --expire 2026-12-31 --note "周末福利" --publish
# 2. 私发哈希码（批量生成 / 可选 --uid 绑人 / 支持负数扣减；活动 ID 随机独立不泄露码段）
node dev/sumeru/gamealgo/redeem.js add --private --count 3 --items "神火种:10,深渊星铁:5" --note "补偿" --publish
node dev/sumeru/gamealgo/redeem.js add --private --uid 123456 --items "神火种:-2" --note "扣回误发" --publish
# 3. 修改 / 停用 / 恢复 / 删除 / 远程兑换总闸
node dev/sumeru/gamealgo/redeem.js edit gift001 --expire none --publish
node dev/sumeru/gamealgo/redeem.js disable gift001 --publish
node dev/sumeru/gamealgo/redeem.js global off --publish
# 4. 调试权限：全局总闸 / 单用户保留身份切换开关
node dev/sumeru/gamealgo/redeem.js admin global off --publish
node dev/sumeru/gamealgo/redeem.js admin add 1272641527 --on --note "开发者主号" --publish
node dev/sumeru/gamealgo/redeem.js admin off 1272641527 --publish
# 5. 查看本机台账（含备注） / 回读线上 JSON
node dev/sumeru/gamealgo/redeem.js list
node dev/sumeru/gamealgo/redeem.js pull
```
