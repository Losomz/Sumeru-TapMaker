# MetaKit：核心全局元数据 Model（`"Meta"`）

`require("sumeru.toolkit.metakit")`，启动时注册为全局 Model `arch:RegisterModel("Meta", Meta)`（与 `Env` 同级），把原本散落在多个文件里的基础元数据统一收口为唯一事实来源：

| 字段 / 方法 | 用途 |
|---|---|
| `Meta.Setup(cfg)` | 声明 `name`、`version`（包版本号）、`saveVersion`（存档版本号）、`saveKey`、`cloudKey`、`admins`（项目本地白名单）、`remoteFile`（默认 `"redeem.json"`）；可选 `fetchConfig` / `getConfig` / `remoteReady`（默认自动桥接 `TelemetryKit`） |
| `Meta.version` / `Meta.saveVersion` | 全项目统一读取版本号：`release.js`、`TelemetryKit`、`SettingsKit`、内置 `DebugPanel` 全部共享这一份 |
| `Meta.BaseSchema(extra)` | 提供通用存档基础字段模板（`settings`、`redeemed`、`sync`） |
| `Meta.RemoteConfig()` / `Meta.RefreshRemoteConfig(cb)` | 统一托管 GameAlgo 远程 `redeem.json` 缓存与实时刷新 |
| `Meta.RedeemRemote()` | 返回 `(remote, remoteFallback)` 直接传给 `RedeemKit.new` |
| `Meta.AdminSource(uid)` / `Meta.IsAdmin(uid)` | 统一判定调试权限（远程禁用 > 本地白名单 > 远程 `admins` > 本地 `-sumeru_dev`，不动 `Env.dev`） |
| `Meta.VersionText()` | 生成统一版本号暗号文案：普通玩家 `游戏名 · v1.0.35`，有调试权限 `游戏名 · V1.0.35` |

## 推荐接入

在项目里建固定配置文件 `scripts/game/config/AppMeta.lua`（`dev/sumeru/release/release.js` 默认自动认它更新 `version`）：

```lua
-- scripts/game/config/AppMeta.lua
return {
 name="我的游戏",
 version="1.0.1",
 saveVersion=1,
 saveKey="my-game.json",
 cloudKey="save",
 admins={"你的TapTap用户ID"},
 remoteFile="redeem.json",
}
```

在 `main.lua` 启动最开头调用 `Meta.Setup(require("game.config.AppMeta"))` 并 `arch:RegisterModel("Meta", Meta)`。
