# Sumeru 框架

可复用能力和使用经验随 `sumeru/` 目录一起迁移。项目专用资源、业务规则和美术规范留在项目中。

## 踩坑速查

遇到引擎或 UI 库的怪现象先看这里。哪个项目踩到新坑，先想能不能做进框架、默认就处理掉（像九宫格那条，带关闭开关）；做不进的写一行到这里，同步后每个项目都能看到。项目自己的业务坑留在项目里。

| 现象 | 原因 | 怎么办 |
|---|---|---|
| 九宫格拉伸后，沿切片线有一条细线，颜色随背后画面变 | 官方九块分开画，每块边缘抗锯齿，接合处透出背后 | **框架已处理**：`UIKit:Attach` 默认装 `SliceSeams`，不用管。详见 [九宫格内部出现细线](toolkit/uikit/README.md#九宫格内部出现细线) |
| Label 按“字号 = 像素”估宽，总放不下 | `fontSize` 是 pt，画出来约 ×4/3 像素；`minFontSize` 只在 `UI.defaultAutoFitText` 打开时才生效 | 窄格子里按字数自己算字号：汉字算 1、数字和符号算 0.55，字号 = floor((格宽 − 2) ÷ (4/3) ÷ 字数)，再夹上下限 |
| `left: "-40%"` 往反方向跑 | 百分比解析丢掉负号，`"-40%"` 等于 `"40%"` | 负的 left / top / margin 一律写像素 |
| 比屏幕大几倍的滚动面板卡 | UI 库不做视口裁剪，屏幕外的也每帧画；ScrollView 每帧递归量内容大小 | 离屏子项设 `props.visibility = "hidden"`（别用 `SetVisible`，会整棵重排）；内容层定宽高时设 `overflow = "hidden"` |
| 试玩或截图脚本整屏黑，validate 却 PASS | 脚本里 `SubscribeToEvent("Update")` 顶掉了 App 的全局 Update（同一事件只留最后一个处理函数） | 每帧逻辑用定时续帧或 TickKit，别订全局 Update |
| `UI.Sprite{...}` 报 redundant-parameter、`SetStyle` 要字符串 | 类名 `Sprite` 跟引擎原生 UI 的 `Sprite` 撞名，LSP 认错 | 外面套一层 `UI.Panel`，挪位置、改大小走那层；构造那行 `---@diagnostic disable-next-line: redundant-parameter` |
| 新版本一上线，老玩家从头开始（存档被清） | 旧 SaveKit 版本号对不上就当新档；拾荒日记 1.0.14 只加了三个字段却把版本 9 升到 10 | 现在读档永远不清档：缺的补默认值、多的丢掉，版本号只决定跑哪些 `migrate` 修补。没上线不动版本号；上线后只加字段也不用写修补。发版前用上一版的真存档跑一遍读档（见 `toolkit/savekit/README.md`“版本修补”） |
| 手机上每次打开本地存档都是空的，每次都问要不要用云端的 | 存档目录里另写了留底文件（拾荒日记 1.0.16 起写 `<key>.v9.bak`、`.before-cloud.bak`） | 存档目录只放存档本身；`SaveKit:Load` 会删掉以前写下的 `.bak` 并在日志里列出目录（见 `toolkit/savekit/README.md`“存档目录”） |
| 广告返回后等很久，或看完后买卖按钮不能点 | 宿主结果缺失或迟到，游戏一直占着交互 | 用 `AdKit:ShowRewardVideo` 统一结算。回到游戏满三秒即结束，保留次数；等待期间只灰广告按钮。错误弹窗的「发送反馈」只上报本次诊断。见 [AdKit](toolkit/adkit/README.md#结算与反馈) |
| 广告一会儿走 GameAlgo、一会儿走宿主，出了问题分不清是哪条 | 每次放广告都先问 GameAlgo 能不能代放，不能就改调宿主再补报，两条路杂在一个函数里 | AdKit 建的时候按顺序选一个策略（blocked / simulate / gamealgo / platform），之后只交给它，不再判断。要在 TelemetryKit.Init 之后建；全局只建一个 |
| 玩久了先卡、再闪退（手机），Lua 内存却不涨 | UI 库 `ImageCache` 和项目自建的 nanovg 图片缓存看过就一直留着、从不释放；拾荒日记走遍全部地点和房子攒到 563 MB 显存 | **框架已处理**：`UIKit:Attach` 默认装 `ImageBudget`（160 MB），超了释放最久没画的图；项目自建的 nanovg 缓存改用 `ImageBudget.Image(path,flags)`。详见 [图片显存预算](toolkit/uikit/README.md#图片显存预算) |
| 边玩边下的图偶尔一直是白的，退出再进时好时坏 | 文件还没下到本地时，`nvgCreateImage` 拿引擎的白色占位建了图，存进缓存后真图下完也换不回来；拾荒日记种的菜变白 | **框架已处理**：`ImageBudget` 建图前先问文件在不在本地，不在就这帧返回 0、发下载，下完再建；UI 库取图同样处理。详见 [没下完的图](toolkit/uikit/README.md#没下完的图) |
| `time:GetTimeSinceEpochMs()` 报 error in function | `Time` 上的 `GetTimeSinceEpochMs` / `GetTimeSinceEpoch` / `GetSystemTime` 是静态函数，用实例 `time` 调类型对不上 | 用类名调：`Time:GetTimeSinceEpochMs()`（返回小数，取整再用） |
| 没发新包的游戏突然首帧全黑，日志每帧刷 `UI color <控件>.color = "..." ... drawn magenta until fixed` 后在 `Render` 报 `attempt to concatenate a table value` | `urhox-libs` 在线热更后，会在 `Widget.Init` 里对所有控件（含 `Widget:Extend` 子类）校验 `color` / `*Color`：非合法颜色串或主题色名会被覆写成洋红 RGBA 表；自定义控件若把该字段当字符串拼接（如老街铁匠铺 1.0.32 的 `ForgeBar.color = "gold"`），会在 `Render` 中抛错并中断 `UI.Render` 导致整屏黑 | 自定义控件的非颜色字符串属性**不要叫 `color` 或 `*Color`**，改用 `tone` / `variant` 等名；如需兼容旧写法，必须在 `Widget.Init(self, props)` 之前取出并置 `props.color = nil`。`dev/sumeru/ui-check.ps1` 与 `shot.sh` 已自动检查 |

## 事件中心

`arch.events`（`framework/TypeEvent.lua`）。注册进架构的对象自带 `SendEvent`、`PostEvent`、`RegisterEvent`、`UnRegisterEvent`、`UnRegisterAllEvent`。

- `obj:PostEvent(key, ...)`：先入队，由主循环每帧调一次 `arch.events:Drain()` 按序派发。**业务系统报告“发生了什么”用这个**，监听者不会插进一个动作的半路；派发时新 Post 的事件同一次处理，单次有上限，防止监听者互相 Post 成死循环。
- `obj:SendEvent(key, ...)`：当场派发，只用在发送方必须等监听者跑完的场合。
- key 必须是非空字符串，传错当场报错。事件名集中写成常量，别散落字符串。
- 监听者报错只打印，不影响发送方和其他监听者。测试里设 `arch.events.strict = true`，报错会重新抛出。
- 排查时设 `arch.events.trace = true`，打印每次派发。
- 开新局、读档时用 `arch.events:ClearQueue()` 丢掉上一局没派发的事件。

## 命令中心

`arch.commands`（`framework/CommandBus.lua`）。注册进架构的对象自带 `SendCommand`、`RegisterCommand`、`UnRegisterCommand`、`UnRegisterAllCommand`。

事件是通知“发生了什么”，命令是请求“帮我改这个”：

- `obj:RegisterCommand(key, fn)`：数据的主人登记自己接哪个命令。一个命令只能有一个接收者，重复登记当场报错。
- `obj:SendCommand(key, ...)`：当场交给接收者执行，返回它的全部返回值（`ok`、扣了多少、丢了哪些）。没人接当场报错；接收者报错原样抛给发命令的人，不吞。
- 用法：游戏按模块分，每个存档字段只有一个主人模块。模块之间要改别人的数据，发命令给主人；读直接读；通知用事件。模块里面照旧直接调，不走命令。
- 命令名和事件名一样集中写成常量。最好再包一层带类型标注的发送函数，调用处有参数和返回值提示。
- 排查时设 `arch.commands.trace = true`，打印每条命令和接收者。测试可以用 `Keys()`、`Owner(key)`、`Sent(key)` 查每个命令有没有人接、整套测试里发过没有。
- 接收者的名字取对象的 `NAME` 字段，注册系统前给它设上，报错和打印才看得出是谁。

## 工具包文档

- [**新项目接入指南：统一元数据、远程 CDK 与内置调试面板**](CDK_AND_DEBUG.md)
- [UIKit：面板宿主、弹窗栈、安全区 SafeArea、内置通用提示 Toast、内置零皮肤调试面板 DebugPanel、UI 绘制经验与九宫格接缝](toolkit/uikit/README.md)
- [AnimationKit](toolkit/animation/README.md)
- [FSM](toolkit/fsm/README.md)
- [FloatingTextKit](toolkit/floatingtext/README.md)
- [AudioKit](toolkit/audiokit/README.md)
- [SaveKit：按结构声明合并的存档读写；CloudSync 云存档（clientCloud 多存一份，冲突让玩家选）](toolkit/savekit/README.md)
- [LoadKit：资源分包按需下载与后台预取](toolkit/loadkit/README.md)
- [AdKit：激励视频唯一入口（建的时候选一个策略）、免广与次数规则 AdFree、广告奖励统一入口 AdReward、电脑版提示移步手机端、广告位配置](toolkit/adkit/README.md)
- [TelemetryKit：数据后台固定上报，事件、字段、看板框架定死，游戏只填 mode / 关名 / 里程碑节点，广告曝光在 AdKit 走 gamealgo 时由 SDK 报](toolkit/telemetrykit/README.md)
- [EnvKit：运行环境（全局 Model "Env"），启动参数 -sumeru_dev 认测试环境，测试面板、广告跳过等测试功能按它开关](toolkit/envkit/README.md)
- [MetaKit：核心全局元数据（全局 Model "Meta"），统一管理游戏名、唯一包版本号、存档版本号、管理员白名单与远程配置](toolkit/metakit/README.md)
- [SettingsKit：通用设置页无皮肤绑定器，统一接管标题 5 连点弹内置调试面板、版本号暗号（v/V）、音频开关、兑换码、云存档与清档](toolkit/settingskit/README.md)
- [RedeemKit：兑换码，游戏内置码 + GameAlgo 远程配置码（长期/短期/哈希私发/绑号/增减道具）+ TapTap 礼包](toolkit/redeemkit/README.md)
- [RankKit：排行榜，clientCloud 整数云变量 + TapTap 昵称，只记历史最高，截图可模拟](toolkit/rankkit/README.md)
- [PoolKit：对象池与帧槽位池（按 System 注册）](toolkit/poolkit/README.md)
- [TickKit：更新调度、时间线倍速与暂停（按 System 注册）](toolkit/tickkit/README.md)

## 接入游戏项目

框架源码只在模板仓库 `Sumeru-TapMaker`（github.com/Losomz/Sumeru-TapMaker）里改，各 TapTap Maker 游戏项目保存一份同步副本于 `scripts/sumeru/`（普通文件，不用 git submodule，构建不受影响）。

- 同步：双击项目根目录的 `同步框架.cmd`，询问是否先更新框架，然后把框架和本地工具（`dev/sumeru/`）同步到当前项目，跑完停住看结果。
- Agent 免询问执行：`powershell -ExecutionPolicy Bypass -File .\dev\sumeru\sync.ps1 -Update`（或 `-NoUpdate`）。
- 框架仓库默认放在与游戏项目同级的 `Sumeru-TapMaker`，没有时自动克隆到那里。
- 项目根目录有 `.project/` 或 `.maker-mcp/` 才算游戏项目，还没远端构建过的项目也能双击同步；两样都没有的是框架仓库，要用 `-Project` 指定目标。新项目接入见模板仓库根目录 README。
- 框架改动在模板仓库提交、推送后，再到各项目双击同步，不要只改项目副本。
- `.meta` 含项目与作者信息，不入本仓库；同步后由各项目用 Maker MCP `generate_resource_meta` 为新文件生成。
- 项目的 UI 布局 `.ui.json` 一律放在 `assets/` 下（Maker 控制台只扫 `assets/`），Controller 放 `scripts/`；`dev/sumeru/ui-check.ps1` 在启动、截图、同步时自动检查。见 [Maker UI 目录与迁移说明](toolkit/uikit/MAKER_UI.md#规范)。
- 业务代码通过 `require("sumeru.toolkit.<kit>")` 引用；框架代码不引用任何业务模块，UIKit 的宿主与项目控件通过 `UIKit:Configure` 注入（见 [UIKit 接入配置](toolkit/uikit/README.md#接入配置)）。
