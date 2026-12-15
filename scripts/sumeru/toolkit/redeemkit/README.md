# RedeemKit：兑换码（内置码 / 远程配置码 / TapTap 礼包）

`require("sumeru.toolkit.redeemkit")` 支持三种码，顺序为：先认内置码 → 没命中走远程配置（如 GameAlgo `redeem.json`）→ 仍没命中再交给 TapTap：

| | 游戏内置码 | 远程配置码（GameAlgo `redeem.json`，推荐） | TapTap 礼包「无服务器兑换」 |
|---|---|---|---|
| 码和奖品放哪 | 游戏配置里 | GameAlgo 远程配置文件（`gamealgo config publish`） | TapTap 后台 |
| 谁判断领没领过 | 游戏存档，同存档限领一次 | 游戏存档，同存档限领一次；支持 `uid` 绑人、`expire` 过期、`disabled` 停用 | TapTap，按账号限领、库存、过期 |
| 加码、改奖品、删码 | 要更新游戏 | **不用更新游戏**，1 秒推上服务器在线生效；私发码存 SHA-256 哈希防抓包 | 后台改，不用更新游戏 |
| Maker 真机 | **能用**（不连网） | **能用**（走已过白名单的 `game-algo-sdk.dictapis.cn`） | **用不了**：地址不在 Maker 网络白名单里，见「注意」 |

**现在 Maker 游戏推荐：老码留内置码保兼容，新码全部走远程配置 `redeem.json`（管理工具见 `dev/sumeru/gamealgo/redeem.js`）。** TapTap 礼包的接入代码留着：等 Maker 团队给地址加了白名单，填上 Client ID 也能用。

官方文档：developer.taptap.cn/docs/sdk/tds-gift/no-server-guide（接口）、…/tds-gift/guide（参数与错误码）。

## 游戏要做的五样

1. **配置**：项目里写一个配置文件，列出内置码和奖品。Client ID 先空着（开了白名单再填，在开发者中心「游戏服务 → 应用配置」，本来就是给客户端用的，可以提交）。
   ```lua
   -- scripts/game/config/Redeem.lua
   local codes={
    ["<补偿码：随机串>"]={{name="钻石",number=100},{name="秘银",number=5}},   -- 奖品名写游戏里的显示名
    ["<福利码：游戏名缩写+版本，如 laojie021>"]={{name="钻石",number=50}},    -- 更新公告里人人能领
   }
   return {clientId="",codes=codes}
   ```
   - 领没领过按存档记，不按人。给玩家的回复都是公开的，一人一个码也拦不住别人看到后拿去用，所以**补偿就用一个共用码**（随机串，10 位以上），要补偿的人都发这一个。
   - 更新公告里可以放一个人人能领的福利码，用好记的词加版本号，奖励比补偿码少。
   - 码写在包里，只适合补偿和小活动，不适合高价值奖励。
   - 发出去的码别删：删了以后玩家再兑会提示「兑换码不对」。
   - 给玩家回复、@ 玩家发码的做法见 `dev/sumeru/publish/论坛公告.md`「回复玩家、发补偿」。
2. **存档字段**：存档里加一张表记领过的内置码，比如 SaveKit schema 里 `redeemed=map(false)`。
3. **入口**：在设置页放一个 `TextField` 输入框和一个「兑换」按钮。请求期间按钮显示「兑换中…」，兑换成功后清空输入框。
4. **发奖函数**：把奖品名对应到游戏里的东西。
   - 奖品名直接用游戏里的显示名，比如「钻石」「金币」「秘银」；
   - 对不上的名字跳过并打日志；
   - 返回一行给玩家看的文字。
5. **数据上报（可选）**：兑换成功时报一条事件，记下活动 ID（内置码就是码本身）和奖品，方便看谁领了、各活动领了多少。

```lua
local RedeemKit=require("sumeru.toolkit.redeemkit")
local C=require("game.config.Redeem")
-- 推荐一键标准接入：自动接好 Meta.RedeemRemote()、Env.IsDev() 测试账号与 cjson（完整指南见 scripts/sumeru/CDK_AND_DEBUG.md）
local kit=RedeemKit.ForMeta({clientId=C.clientId,codes=C.codes,redeemed=function() return app.p.redeemed end})

function App:Redeem(code,onDone)
 local targetP,targetGen=self.p,self.saveGen
 kit:Execute(code,{
  guard=function() return self.p==targetP and self.saveGen==targetGen end,
  grant=function(items) return Redeem.Grant(targetP,items) end,   -- 游戏自己按名字发奖（可返回 undo）
  save=function() return self:Save() end,                         -- 存档失败自动回滚已领标记与物品
  sfx=function() self:Sfx("popup") end,
  notice=function(text,dur) self:Notice(text,dur) end,
  onDone=function(ok) self.dirty=true;if onDone then onDone(ok) end end,
 })
end
```

## 接口

| 接口 | 说明 |
|---|---|
| `RedeemKit.new(opts)` | `codes`：内置码 `{[码]={{name, number, q}, ...}}`，大小写不分（支持非零整数，正数发奖、负数扣减）。`remote(done)`：现拉远程配置的函数，完成调 `done(ok, jsonOrTable, err)`；`remoteFallback()`：现拉失败时回退的缓存（如 `TelemetryKit.GetConfigFile("redeem.json")`）；`hash`：可选哈希函数（默认自动用 `sdk.Sha256.hex`，同时兼容内置 `Sha1.hex`）；`serverTime`：可选服务器时间戳函数（默认优先 `common.get_server_time()`）；`tz`：过期日时区（默认 8 北京时间）。`redeemed`：返回存档里记已领码那张表的函数。`clientId` / `region` / `json` / `messages` / `simulate` 同旧版 |
| `RedeemKit.ParseRemote(raw, json)` / `RedeemKit.IdKey(v)` | 解析远程配置 JSON 文本或表；用户 ID 规整成整数字符串 |
| `RedeemKit.ForMeta(opts)` | 一键项目工厂：自动接好 `Meta.RedeemRemote()`、`Env.IsDev()` 测试账号与 `cjson`，各项目建兑换系统只需一行 |
| `RedeemKit.Grant(items, handlers)` / `kit:Execute(code, opts)` | 通用奖品分发器与完整兑换闭环：框架包办正负增减路由、文案拼装、存档、音效、提示与 `TelemetryKit.Redeem` 埋点，项目只需传几行本游戏物品映射 |
| `kit:Redeem(code, callback)` | 输入只去掉空白。先查内置码（不分大小写），命中就当场发奖、把码记进 `redeemed()` 的表，`activityId` 是码本身；没命中再交给 TapTap，大小写原样提交（TapTap 随机码是小写）。成功回调 `callback(true, {activityId, items={{name, number}}})`，失败回调 `callback(false, {code, message})`。每次只回调一次 |
| `kit:IsBusy()` | 上一个请求还没返回 |
| `RedeemKit.UserId()` | 当前 TapTap 账号 ID，依次尝试 `GetUserId()`、`clientCloud.userId`、`lobby:GetMyUserId()`。拿不到返回 nil |
| `RedeemKit.Sign(ts, nonce, clientId)` | `sha1(ts .. nonce .. clientId)`，结果是小写十六进制 |
| `RedeemKit.Messages` | 默认提示语，见下表 |

以下几种情况当场失败，不发请求：

| 情况 | 失败原因 `code` |
|---|---|
| 码为空 | `empty` |
| 不是内置码，也没配 Client ID | 配了内置码时 `invalid`（兑换码不对），否则 `closed` |
| 内置码这个存档领过了 | `100025`（已经领过了） |
| 上一个请求还没返回 | `busy` |
| 拿不到账号 ID | `no_user` |

账号 ID 会作为 `character_id` 发给 TapTap，「每人限领」就是按它判断的。

**默认提示语**

| `code` | 提示 |
|---|---|
| `invalid` / `wrong_user` / `disabled` / 100001 / 100016 / 100006 / 100012 / 100008 / `HTTP 451` | 兑换码无效（防撞码探测，对外统一模糊提示；内部 `res.code` 仍保留真实原因，远程限号码未登录同样对外提示「兑换码无效」） |
| 100017 / 100025 | 已经领过了 |
| `no_user`（TapTap 礼包接口未登录） | 登录 TapTap 后才能兑换 |
| `network` | 网络不好，稍后再试 |
| 其他错误码，或 `HTTP 403` 这类 | 兑换失败（原因） |

引擎（原生）遇到非 2xx 只把状态码交给 `OnError`，TapTap 的错误 JSON 拿不到，所以 TapTap 用 4xx 回的错误只能按状态码认。已实测：码不存在 451、签名错 422；其他错误先显示「兑换失败（HTTP 状态码）」，测到新的就往 `Messages` 里补。

每次失败日志里都会打一行 `[RedeemKit] 兑换失败 error=… message=… dev=… hint=…`，排查先看这一行。

## 在 TapTap 后台建礼包活动

1. 打开开发者中心 → 你的游戏 → 运营工具 → 礼包，新建活动。兑换方式选**无服务器兑换**，选错会报 100018。
2. 选码的类型：
   - **通兑码**：多人共用一个码，每人限领一次。适合全员活动，可以直接贴在公告里。
   - **唯一码**：一个码只能被用一次。适合补偿指定的玩家，要私下发给本人。公开贴出去会被别人先用掉。
3. 填奖品：**奖品名必须和游戏里的显示名完全一致**，数量填整数。名字对不上的奖品，游戏会跳过不发。
4. 打开活动列表里的上架开关。不上架的话，码兑换不了（Unity 下会返回 HTTP 422）。
5. 码在「礼包活动 → 数据 → 导出」里导出 CSV，用到哪些码也在这里看。

## 注意

- **Maker 真机连不上 TapTap 礼包（已实测，2026-11-14）。** 真机日志：`HttpClient:Send blocked: URL is not in the whitelist`，玩家看到「网络不好」。
  - Maker 运行时只放行白名单里的地址（engine-docs `recipes/http.md`：整串匹配，加白名单要联系 TapTap 制造团队）。开发者没有自助入口，TapTap CLI、Maker CLI、项目配置里都没有。
  - 平台内置的白名单只有官方服务，比如 GameAlgo 数据上报的 `game-algo-sdk.dictapis.cn` / `game-algo-admin.dictapis.cn`（按域名放行），所以数据上报能用、礼包不能。
  - 要加的地址是 `https://poster-api.xd.cn/api/v1.0/cdk/game/submit-simple`（海外 `poster-api.xd.com`）。加上之前用内置码，Client ID 空着，不然打错码也只会提示「网络不好」。
- **安全性。** 兑换结果直接返回到客户端，可能被截取伪造，官方也说明这种方式的安全系数比有服务器的方式低。适合补偿和活动，不适合发高价值奖励。
- **手机时间要准。** 时间戳只有一分钟有效期，手机时间偏差太大时，TapTap 会拒绝请求。
- **本地预览拿不到账号 ID。** 提示「登录 TapTap 后才能兑换」是正常的，要扫测试码进游戏试。
