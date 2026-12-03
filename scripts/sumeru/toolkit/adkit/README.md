# AdKit：激励视频

`require("sumeru.toolkit.adkit")` 返回激励视频的唯一入口。游戏只调 `Show` / `ShowRewardVideo`，结果从回调拿；怎么放由建 AdKit 时选好的一个策略决定。

```
AdKit（Show / ShowRewardVideo / CanRequest / IsBusy …）
  └─ strategy：AdKit.new 时选一次，之后不换
       ├─ blocked   BlockedAd：这台设备看不了广告（TapTap PC 版），每次回一次失败
       ├─ simulate  SimulateAd：测试环境，不放广告，当场按看完回成功
       ├─ gamealgo  GameAlgoAd：交给 GameAlgo SDK 放，ad_view 由它报
       └─ platform  PlatformAd：直接调宿主 sdk:ShowRewardVideoAd，不报数
```

按顺序取第一个成立的（只在 `Select()` 里判断，`new` 时调一次；日志 `[AdKit] 激励广告走 <name>`）：

1. `blocked`，不传按 `EnvKit.IsPCRelease()` → blocked
2. `simulate`，不传按 `EnvKit.Has("skipAds")` → simulate
3. `TelemetryKit.AdsReady()`（GameAlgo 初始化成功）→ gamealgo
4. 都不是 → platform

- 选了就不换：每次请求都交给同一个策略，不再判断环境。gamealgo 模式下平台那条完全不参与，反过来也一样。
- 所以 AdKit 要在 `TelemetryKit.Init` 之后建。
- 中途改了环境（`Env.Enable` / `Env.Override`）要再调一次 `ad:Select()` 才换。
- `IsBlocked()`、`IsSimulate()`、`Strategy()` 只看选中的是哪个。

```lua
local AdKit=require("sumeru.toolkit.adkit")
local ad=AdKit.new({sdk=sdk})   -- 测试环境自动跳过，电脑正式版自动拦下（见 EnvKit）

ad:ShowRewardVideo(function(result, record)
    if result.success then
        GrantReward()
    elseif record.outcome == "incomplete" then
        ShowToast("广告没看完，本次没扣次数。")
    else
        -- 游戏的确认面板先关闭，再调用 onYes。按返回键或点背景只关闭。
        OpenConfirm(ad:ErrorDialog(record, record.detail))
    end
end, "gift")
```

## 统一等待、保底结算与自动埋点

`AdKit` 统一接管一次广告请求的全程等待、超时保底和诊断上报；对业务只暴露唯一的布尔结果 `granted`（`true` 发奖 / `false` 不发奖）：

- **统一真实时间戳等待**：只维护一个基于 `Time:GetTimeSinceEpochMs()` 的绝对截止时间 `deadline = start + timeoutMs`（默认 `timeoutMs = 100000` 即 100 秒，可在 `AdKit.new({timeoutMs=...})` 修改；支持 `ResumeRewardVideo` 跨进程恢复原截止时间）。当帧同步回调立即收场，未回调进入统一等待。
- **过了截止才回来，当场再看一眼**：玩家在广告里点去了别的游戏、回来已过 `timeoutMs`，从第一次发现过期起再等 `Request.LATE_GRACE_MS`（2 秒），平台排着队的回调这时候到就照常结算（看完就正常发奖），到不了才按超时走保底。冷启动接回的请求收不到旧进程的回调，直接超时。**广告一定当场了结，收场后再来的回调一律丢掉、绝不补发**：砍价、客人这类现场早就没了，补发只会出错。
- **每日 3 次超时保底（`aidDaily = 3`）**：按真实自然日计算（可通过 `aidState = function() return save.adAid end` 接入存档持久化）。**只有等满超时未收到任何回调（`timeout`）才走保底**；收到失败回调（`fail`）、未受理（`rejected`）、提前关闭（`incomplete`）、主动取消（`cancelled`）一律按失败/未完成算，不发奖、不扣保底次数。
- **不污染真实广告收入，且自动上报诊断埋点**：
  - 超时保底走纯本地业务发奖，绝不调用 `GameAlgo.TrackAdPlacement` 上报 `ad_view`，保证 GameAlgo 广告收入严格按真实回调统计。
  - 一旦进入超时保底（`timeout_aid`）、保底耗尽（`timeout_exhausted`）、失败（`fail`）、未受理（`rejected`）、取消（`cancelled`）等分支，`AdKit:Settle` **当场自动上报** GameAlgo `_ad_issue` 与宿主 TapDB `ad_error_feedback`，不再依赖玩家手点反馈按钮。

| 宿主结果 | 结局 | 给业务 `granted` | 处理与玩家提示 |
| --- | --- | --- | --- |
| 首个及时回调为布尔值 `success=true` | `ok` | **`true`** | 正常发奖，不占保底 |
| 等满 `timeoutMs` 未收到回调，且今日保底剩余 > 0 | `timeout` (`assisted=true`) | **`true`** | **扣 1 次保底并照常发奖**，弹窗告知“未收到广告结果，已为你保底结算，奖励照发（今日保底剩余 X/3 次）” |
| 等满 `timeoutMs` 未收到回调，但今日保底已用完 | `timeout` (`assisted=false`) | **`false`** | 不发奖、保留点位次数，弹窗告知“今日 3 次保底已用完，本次不扣次数” |
| 宿主回调 `success=false`（含 `embed manual close`、播放失败、不支持） | `incomplete` / `fail` | **`false`** | **算失败/未看完**，不发奖、不扣次数、不占保底 |
| 未回调且 SDK 抛错，或受理值非 `true` | `rejected` | **`false`** | 当场结束，提示未能开播，不扣次数 |
| 玩家点等待页「不等了」（`Cancel`） | `cancelled` | **`false`** | 当场结束，不发奖、不扣次数、不占保底；迟到回调一律丢弃 |

## 等结果与取消

等回调期间用 `ad:WaitInfo()`（`AdReward` 同名）给玩家显示简短状态、倒计时和满 2 秒后露出的「不等了」按钮：

- 当前状态：`正在等广告平台回传，收到即发奖`
- 超时说明（按 `AidLeft()` 自动切换）：有保底时显示 `超时未收到将保底发奖（今日剩 X 次）`，用完时显示 `今日保底已用完，超时不扣次数`。
- 主动取消：等满 `Request.CANCEL_AFTER_MS`（2 秒）露出 `不等了`（`取消不扣次数，本次不发奖`），点击调 `ad:Cancel()`。

```lua
local info=ad:WaitInfo()                  -- AdReward 也有同名方法
if info then
    ShowWait(info.title, info.body, info.clock)
    ShowCancel(info.cancel, info.hint)    -- cancel 为 nil 时先别露按钮
end
```

## 免广与次数：AdFree + AdReward

广告点（按钮）只管触发结算，不判断免广，也不自己计次；免广由入口自己控制。

- `AdFree`（`sumeru.toolkit.adkit.AdFree`）：纯规则，不播广告。状态是存档里的一张表。
- `AdReward`（`sumeru.toolkit.adkit.AdReward`）：统一入口。先查次数；免广时直接发奖，否则播激励视频，完整看完才发奖。

默认规则，数值都可以配置：

| 配置 | 默认 | 含义 |
| --- | --- | --- |
| `dailyCap` | 50 | 每天广告奖励总次数。看广告和免广直领加在一起算，免不免广都一样，免广只是跳过视频 |
| `dailyTarget` | 15 | 当天完整看满几次，当天剩下的次数直接领 |
| `streakDays` | 3 | 连续几天看满，开启长期免广 |
| `passDays` | 15 | 长期免广持续几天，开启当天算第 1 天；期间每天也是 `dailyCap` 次，全部直接领 |
| `limits` | `{}` | 各广告点每天上限，如 `{hawk=4,gift=3}`；没登记的广告点只受总上限约束 |

```lua
local SaveKit=require("sumeru.toolkit.savekit")
local AdKit=require("sumeru.toolkit.adkit")
local AdFree=require("sumeru.toolkit.adkit.AdFree")
local AdReward=require("sumeru.toolkit.adkit.AdReward")

-- 存档结构：免广状态用框架给的声明
local schema={ads={free=AdFree.Schema()}}

local rules=AdFree.new({dailyCap=50,dailyTarget=15,streakDays=3,passDays=15,limits={hawk=4,gift=3}})
-- 读档后整理一次（跨天清零、旧版永久免广转成长期免广）
data.ads.free=rules:Normalize(data.ads.free)

local ads=AdReward.new({
 ad=AdKit.new({sdk=sdk}),
 rules=rules,
 state=function() return data.ads.free end,
 notice=function(text) ShowToast(text) end,
 save=function() SaveGame() end,
 onError=function(dialog) OpenConfirm(dialog) end, -- 面板先关闭，再调用 dialog.onYes
 onStart=function(placement) SetAdButtonBusy(placement) end,
 onEnd=function() RefreshAdButtons() end,
})

-- 广告点：只管发奖，返回提示；返回 nil 表示奖励已失效，不发也不计这个点的次数
ads:Reward("gift",function() AddItem("steel",5);return "旅商赠礼：精钢 ×5" end)
-- 只推进免广进度、没有奖励的按钮
ads:Watch("ad_free")
-- UI
local s=ads:Status()   -- free、pass、passDaysLeft、todayViews/dailyTarget、streak/streakDays、todayTotal/dailyCap、left
local left=ads:Left("gift")  -- 这个广告点今天还能领几次，已算上总上限
```

- 领取奖励前重新核对存档、当天日期和额度。领取成功后扣一次总额度和点位额度。奖励失效（`grant()` 返回 nil）、发奖异常或广告失败时保留两项额度和免广进度。
- `Watch(placement)` 用于只看广告攒免广进度的按钮，完整观看计一次总额度。技术异常交给 `onError(dialog, record)`，仅提供 `notice` 的项目会收到对应的一句提示。
- 免广进度只认完整看完的广告；已免广（当天看满或长期免广中）时不再推进。
- 连续天数按本地日历算，漏掉一天就归零；长期免广期间不会断，到期后重新累计。
- 旧版存档里的 `permanent`（永久免广）读档时改成从当天起的长期免广，`freeUses` 并进当天总次数。
- 提示文案在 `AdReward.TEXTS`，`new` 时传 `texts` 覆盖其中几条即可。

## 数据后台

广告曝光 `ad_view` 只在 gamealgo 策略下由 GameAlgo SDK 报，游戏只在调广告时传广告位 key，不用自己埋点：

- `AdReward:Reward(key,grant)` / `Watch(key)` 自动把 key 传给 AdKit。
- 自己调的：`ad:ShowRewardVideo(done,key)`。
- key 要在 `TelemetryKit.Init` 的 `ads` 里登记 gap_ ID（`dev/gamealgo/ad-placements.yaml` 登记后拿到）。
- gamealgo：SDK 调宿主、拿到结果时报。key 没登记这次就失败，不改走宿主。
- blocked、simulate、platform：不报（platform 是 GameAlgo 没起来，报不了）。
- `AdKit.new({sdk=...})` 传宿主 `sdk` 本身，别再包一层埋点的壳（老写法 `Telemetry.WrapAds`）：SDK 代放时调的是全局 `sdk`。

## 电脑版

TapTap PC 版没有激励广告。框架的处理：在电脑上玩正式版时，广告按钮照常显示，点了提示「因设备限制，无法观看广告，请移步手机端」；存档靠 [CloudSync](../savekit/README.md) 跟账号走，玩家换到手机上接着玩、看广告。

| 情况 | 结果 |
| --- | --- |
| 手机 | 照常播广告 |
| 测试环境（启动参数带 `-sumeru_dev`：`play.ps1`、`shot.sh`） | 跳过，按看完发奖 |
| Maker 自带的本地预览（加不了参数） | 当正式版：电脑上提示移步手机端 |
| 电脑正式版，要看广告 | 不播，提示 `AdReward.TEXTS.device`，不发奖、不计次 |
| 电脑正式版，已经免广（当天看满或长期免广） | 照常直接领。免广状态在存档里，手机上攒的电脑上也能用 |

上电脑端前要做的：

1. 建广告用 `AdKit.new({sdk=sdk})`，不传 `simulate`、`blocked`。
2. 广告按钮都走 `AdReward` 的 `Reward` / `Watch`。自己直接调 `ad:ShowRewardVideo` 的，失败时 `result.msg==AdKit.BLOCKED` 要提示 `AdReward.TEXTS.device`。
3. 按 [EnvKit · 接入](../envkit/README.md#接入) 注册 Env、启动脚本带 `-sumeru_dev`；代码里其他「桌面 = 本地开发」的判断都换成 `EnvKit.IsDev()`：数据后台的调试标记、兑换码的测试账号、排行榜 `simulate` 等。搜 `IsDesktopPlatform`，剩下的只能是画面、操作上真的分手机和电脑的。
4. 接上 CloudSync，玩家才能把电脑上的进度带到手机。
5. 平台怎么开见 [发布物料 · 规则](../../../../dev/sumeru/publish/README.md#规则) 第 10 条。

提示文案可以在 `AdReward.new` 时用 `texts={device="..."}` 换掉，保持一句话。

自检和截图（测试环境默认跳过广告，要手动切到电脑正式版）：

```lua
local Env=require("sumeru.toolkit.envkit")
Env.Override(false)                         -- 之后的广告请求都当成电脑正式版
local ads=AdReward.new({ad=AdKit.new({sdk=nil}),rules=rules,state=...,notice=function(t) said=t end})
ads:Reward("gift",grant)                    -- 返回 false，said==AdReward.TEXTS.device，grant 没被调用
Env.Override(nil)                           -- 恢复
```

也可以直接 `AdKit.new({sdk=sdk,blocked=true})`，不动全局。

## 广告位配置（上线前必查）

广告位由宿主从项目 `.project/settings.json` 的 `@runtime.ad` 读取，Lua 不写也不硬编码任何广告位 ID。

1. 先读 `maker://ads-integration-guide`，确认当前游戏的项目绑定及本地配置文件。
2. 在同一项目目录调用 `get_ad_config` 确认 `ad.status == 1`，并核对本地 `@runtime.ad` 和返回配置的全部字段，仅忽略 `synced_at`。远端调用成功后仍需单独验证本地配置。
3. 遇到缺失或差异时按指南处理。配置验证通过后阅读当前项目的 `engine-docs/recipes/sdk.md`，在支持广告的真机上核验播放、结算和反馈到达。

`dev/sumeru/setup.ps1`（每次同步框架时运行）会检查：项目脚本用到广告而 `settings.json` 缺 `@runtime.ad` 时给出警告。
