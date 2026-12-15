# SettingsKit：通用设置页逻辑绑定器（无皮肤）

`require("sumeru.toolkit.settingskit")`。每个游戏按自己的美术规范画 `settings.ui.json`，控制器把对应控件交给 `SettingsKit.Bind` 即可统一接管通用逻辑：

- **标题 5 连点调试入口**：管理员在 3 秒内连点标题 5 次自动打开框架内置零皮肤调试面板（`ui:OpenDebug()`），普通玩家点击完全静默；
- **版本号暗号**：自动把底部版本号设为 `Meta.VersionText()`（普通玩家 `游戏名 · v1.0.35`，有调试权限 `游戏名 · V1.0.35`）；
- **玩家游戏内 ID 展示与一键复制（`uid`）**：自动读取引擎 `RedeemKit.UserId()`（SCE 小游戏账号 ID，与 TapTap 社区主页 ID 不同）并展示在设置页，点击一键复制到系统剪贴板并弹提示，便于客服/玩家补偿精准绑号；
- **通用开关**：背景音乐、音效、震屏等自动切布尔值、更新开/关文案与颜色；
- **兑换码**：防重复点击、「兑换中…」文案切换、成功后自动清空输入框（调用 `Clear()` 重置光标），并规避引擎 `TextField` 在 Web 鼠标端 `Ctrl+V` 的双粘贴问题；
- **云存档**：自动把 `CloudSync:Status()` 翻成统一文案与「同步 / 处理」按钮；
- **清除存档**：统一绑定清档回调；`Hide()` 里一句 `binder:Unbind()` 释放全部事件。

## 用法

```lua
local SettingsKit=require("sumeru.toolkit.settingskit")

function Settings:Show()
 local app=self.app
 self.kit=SettingsKit.Bind({
  ui=app.ui,
  notice=function(text,dur) app:Notice(text,dur) end,
  sfx=function() app:Sfx("click") end,
  wrap=function(fn) app:Action(fn) end,
  title=self.titleBox,
  version=self.ver,
  uid={label=self.uid,button=self.uidCopy,prefix="玩家 ID："},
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
