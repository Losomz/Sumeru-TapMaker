# 新项目接入指南：统一元数据、远程 CDK 与内置调试面板

本指南面向所有基于 `Sumeru-TapMaker` 的新老项目：把**版本号、存档版本、远程兑换码（长期/短期/私发哈希/正负扣减）、通用设置页逻辑、身份+状态双重核验的零皮肤调试面板**全部收口到框架，新项目只需按下面 4 步接好映射即可复用。

---

## 第 1 步：声明唯一元数据（`AppMeta.lua`）

在项目里新建固定文件 `scripts/game/config/AppMeta.lua`（`dev/sumeru/release/release.js` 默认自动认它更新包版本号，无需再手写正则）：

```lua
-- scripts/game/config/AppMeta.lua
return {
 name="我的游戏",
 version="1.0.1",                 -- 唯一包版本号（release.js / TelemetryKit / 设置页 / 调试面板全读它）
 saveVersion=1,                   -- 唯一存档结构版本号（SaveKit / CloudSync / 调试面板全读它）
 saveKey="my-game.json",          -- 本地存档文件名（上线后勿改）
 cloudKey="save",                 -- 云存档 key（上线后勿改）
 admins={"你的TapTap用户ID"},      -- 项目本地默认管理员白名单（只写本项目，不写进框架）
 remoteFile="redeem.json",        -- GameAlgo 远程配置文件名
}
```

在 `scripts/main.lua` 启动最开头初始化并注册为全局 Model `"Meta"`（与 `"Env"` 同级）：

```lua
local Env=require("sumeru.toolkit.envkit")
local Meta=require("sumeru.toolkit.metakit")
local AppMeta=require("game.config.AppMeta")

Meta.Setup(AppMeta)
graphics.windowTitle=Meta.name
-- 架构建好后注册全局 Model：
arch:RegisterModel("Env",Env)
arch:RegisterModel("Meta",Meta)
```

> 说明：使用框架标准 `TelemetryKit` 的新项目，`Meta.Setup(AppMeta)` 会自动桥接 `TelemetryKit.FetchConfigFile` / `GetConfigFile` / `Ready`，无需额外配置；如果老项目用了自建 `Telemetry.lua`，只需在初始化 SDK 后调用一次 `TelemetryKit.UseSdk(GA, ...)` 即可走完全一致的统一入口。

---

## 第 2 步：接入远程 CDK（只需写一份本游戏物品映射）

不同游戏的货币、背包和装备结构各不相同，所以框架包办 90% 的校验、发奖路由、文案拼装、存档、提示与埋点，**项目只需写一份物品映射函数**：

```lua
-- scripts/game/systems/Redeem.lua
local RedeemKit=require("sumeru.toolkit.redeemkit")
local Redeem={}

function Redeem.Grant(p,items)
 return RedeemKit.Grant(items,{
  ["钻石"]=function(n) p.diamond=math.max(0,p.diamond+n) end,
  ["金币"]=function(n) p.gold=math.max(0,p.gold+n);return n>0 and (n.." 金币") or ("金币 "..n) end,
  default=function(name,n,q)
   local id=lookupItemId(name)    -- 按本游戏物品表把中文显示名映成道具 ID
   if not id then return false end
   addItem(p,id,n,q)              -- 支持正数发放、负数扣减（保底到 0）与可选品质 q
   return true
  end,
 })
end

return Redeem
```

在 `App` 中用**一键工厂 + 完整闭环**两行接入：

```lua
-- 初始化（自动接好 Meta.RedeemRemote()、Env.IsDev() 测试账号与 cjson）
self.redeem=RedeemKit.ForMeta({clientId="",codes={},redeemed=function() return self.p.redeemed end})

-- 触发兑换（自动核验 → 发奖 → 存档 → 音效 → 提示 → TelemetryKit.Redeem 上报 _redeem）
function App:Redeem(code,onDone)
 self.redeem:Execute(code,{
  grant=function(items) return Redeem.Grant(self.p,items) end,
  save=function() self:Save() end,
  sfx=function() self:Sfx("popup") end,
  notice=function(text,dur) self:Notice(text,dur) end,
  onDone=function(ok) self.dirty=true;if onDone then onDone(ok) end end,
 })
end
```

---

## 第 3 步：设置页接入 `SettingsKit`（外观归游戏，逻辑归框架）

项目按自己的美术规范画 `assets/game/ui/panels/settings/settings.ui.json`（顶部标题包一层可点击容器 `title-box`，底部放一行版本号 `Label`），控制器把控件交给 `SettingsKit.Bind`：

```lua
local SettingsKit=require("sumeru.toolkit.settingskit")

function Settings:Show()
 self.kit=SettingsKit.Bind({
  ui=app.ui,
  sfx=function() app:Sfx("click") end,
  wrap=function(fn) app:Action(fn) end,
  title=self.titleBox,       -- 管理员 3 秒内连点 5 次弹内置调试面板；普通玩家完全静默
  version=self.ver,          -- 自动写入暗号：普通「游戏名 · v1.0.1」/ 有权限「游戏名 · V1.0.1」
  toggles={state=function() return app.p.settings end,items={{key="music",widget=self.music},{key="sfx",widget=self.sfx}},
   onChange=function() app:SyncAudio();app:Save() end},
  redeem={input=self.code,button=self.redeem,submit=function(code,done) app:Redeem(code,done) end},
  cloud={label=self.cloud,button=self.sync,status=function() return app.sync:Status() end,onSync=function() app:CloudSync() end},
  reset={button=self.reset,onReset=function() app:Confirm(...) end},
 })
end
function Settings:Refresh() if self.kit then self.kit:Refresh() end end
function Settings:Hide() if self.kit then self.kit:Unbind();self.kit=nil end end
```

---

## 第 4 步：内置零皮肤调试面板（0 行 UI 代码）

- `UIKit:Attach` 自动注册框架内置调试面板 `"sumeru-debug"`（纯色暗底、零项目图片依赖、横竖屏自适应），项目**无需建任何 `debug.ui.json` 或注册面板**。
- 自带信息：游戏名、包版本、存档版本、运行平台、当前 TapTap 账号 ID、权限来源、远程双闸与码/号数量，以及「刷新远程配置」按钮。
- 后续按需加项目专属调试按钮，只需在业务初始化时注册（最多 6 个）：

```lua
local DebugPanel=require("sumeru.toolkit.uikit.debug.DebugPanel")
DebugPanel.AddAction("add_gold","金币 +10000",function(app) app.p.gold=app.p.gold+10000;app:Save() end)
```

---

## 身份 + 状态双重核验规则

调试面板与远程兑换均采用「**身份核验 + 状态核验**」双重闸门（线上生效；本地 `-sumeru_dev` 离线开发不受远端熔断锁死）：

1. **调试权限（`Meta.IsAdmin` / `Env.CheckAccess`）**：
   - 全局总闸 `debug.enabled == false` → 全服熔断（连本地白名单也关闭）；
   - 单用户 `debug.users[uid]` → 检查 `enabled` 开关（设为 `false` 可保留身份记录并覆盖关闭本地白名单）、可选 `expire` 过期日（北京时间含当天）与可选细粒度 `flags`；
   - 未命中远程单用户规则时，再检查项目本地 `AppMeta.admins`。
   - **权限判定不动 `Env.dev`**，不会误跳过白名单账号的真机激励广告，也不改变正式数据口径。
2. **远程兑换码**：
   - 全局总闸 `redeem.enabled == false` → 暂停全部远程码兑换；
   - 单条依次核验状态（`enabled`）、限定账号（可选 `uid`）、过期时间（`expire`，优先服务器时间）、本存档防重领（`p.redeemed[id]`）；
   - 私发码线上仅存 `SHA-256` 哈希防抓包，`note` 备注仅留本机台账 `.gamealgo/redeem-ledger.json`（已被 `.gamealgo/.gitignore` 全忽略），推送时自动剥离。

---

## 日常运维命令（`dev/sumeru/gamealgo/redeem.js`）

```bash
# 公开长期码（不写 --expire） / 短期码（写 --expire YYYY-MM-DD）
node dev/sumeru/gamealgo/redeem.js add --code gift001 --items "钻石:100,强化石:5" --expire 2026-12-31 --note "周末福利" --publish
# 私发哈希码（批量生成 / 可选 --uid 绑人 / 支持负数扣减）
node dev/sumeru/gamealgo/redeem.js add --private --count 3 --items "神火种:10,深渊星铁:5" --note "补偿" --publish
node dev/sumeru/gamealgo/redeem.js add --private --uid 123456 --items "神火种:-2" --note "扣回误发" --publish
# 修改 / 停用 / 恢复 / 删除 / 远程兑换总闸
node dev/sumeru/gamealgo/redeem.js edit gift001 --expire none --publish
node dev/sumeru/gamealgo/redeem.js disable gift001 --publish
node dev/sumeru/gamealgo/redeem.js global off --publish
# 调试权限：全局总闸 / 单用户保留身份切换开关
node dev/sumeru/gamealgo/redeem.js admin global off --publish
node dev/sumeru/gamealgo/redeem.js admin add 1272641527 --on --note "开发者主号" --publish
node dev/sumeru/gamealgo/redeem.js admin off 1272641527 --publish
# 查看本机台账（含备注） / 回读线上 JSON
node dev/sumeru/gamealgo/redeem.js list
node dev/sumeru/gamealgo/redeem.js pull
```
