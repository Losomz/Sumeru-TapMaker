# MetaKit：核心全局元数据 Model（`"Meta"`）

`require("sumeru.toolkit.metakit")`，启动时注册为全局 Model `arch:RegisterModel("Meta", Meta)`（与 `Env` 同级），把原本散落在多个文件里的基础元数据统一收口为唯一事实来源：

| 字段 / 方法 | 用途 |
|---|---|
| `Meta.Setup(cfg)` | 声明 `name`、`version`（包版本号）、`saveVersion`（存档版本号）、`saveKey`、`cloudKey`、`admins`（项目本地白名单）、`remoteFile`（默认 `"redeem.json"`）、`remoteTTL`（默认 60 秒）、`redeemFallbackTTL`（默认 300 秒）、`remoteTimeout`（默认 12 秒）；可选 `fetchConfig` / `getConfig` / `remoteReady`（默认自动桥接 `TelemetryKit`） |
| `Meta.version` / `Meta.saveVersion` | 全项目统一读取版本号：`release.js`、`TelemetryKit`、`SettingsKit`、内置 `DebugPanel` 全部共享这一份 |
| `Meta.PlayerSchema(extra)` / `Meta.BaseSchema(extra)` | 提供通用存档基础字段模板（`redeemed` 已使用 `SaveKit.map(false)` 防编解码丢键；`settings`/`redeemed` 放 player 结构，`sync` 放根级） |
| `Meta.RemoteConfig()` / `Meta.FreshRemoteConfig()` / `Meta.RefreshRemoteConfig(cb, opts)` | 统一托管 GameAlgo 远程 `redeem.json` 缓存、单调序号防乱序覆盖与实时刷新（`Update(dt)` 由 `UIKit:Update` 自动每帧推进超时与 TTL） |
| `Meta.RedeemRemote()` | 返回 `(remote, remoteFallback)` 直接传给 `RedeemKit.new`（与手动刷新共用更新序号） |
| `Meta.AdminSource(uid, opts)` / `Meta.IsAdmin(uid, opts)` / `Meta.HasFlag(feature, uid)` | 统一身份 + 状态双重核验（正式服默认 fail-closed 要求新鲜已核验远程配置；全局 `debug.enabled` 总闸 → 单用户 `debug.users[uid].enabled` / `expire` / `flags` → 本地白名单；本地 `-sumeru_dev` 不受锁死，不动 `Env.dev`） |
| `Meta.RemoteSummary()` | 汇总远程总闸、有效公开/私发码数量与有效调试账号开/总数（供内置 `DebugPanel` 展示） |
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
