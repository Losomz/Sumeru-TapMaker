# dev/sumeru：本地一键工具

随模板同步，项目里不要改；项目自己的配置写在 `dev/launch.json`。

| 做什么 | 双击 | PowerShell（项目根目录） | Git Bash（项目根目录） |
|---|---|---|---|
| 启动游戏窗口 | `启动游戏.cmd` | `.\启动游戏.cmd` 或 `.\dev\sumeru\play.ps1 [-Width 720 -Height 1280]` | `bash dev/sumeru/play.sh [宽] [高]` |
| 关闭游戏窗口 | `关闭游戏.cmd` | `.\关闭游戏.cmd` | `powershell -File dev/sumeru/stop.ps1` |
| 清除本游戏存档 | `清除存档.cmd` | `.\清除存档.cmd` | — |
| 截图 + 运行时报错检查 | — | — | `bash dev/sumeru/shot.sh <场景> [帧数] [宽] [高]` |
| 检查 UI 布局与 color 属性（启动、同步时自动跑） | — | `.\dev\sumeru\ui-check.ps1` | — |
| 检查发布物料（出包前 / 出包后） | — | `.\dev\sumeru\publish-check.ps1` / `-Remote` | — |
| 发布：定版本号、公告草稿、备包（版本号 + 全量测试 + 发布前检查）、上线后发公告换公告位、版本一览 | — | — | `node dev/sumeru/release/release.js <命令>`，见 [release/README.md](release/README.md) |
| 同步框架与工具（同步完自动提交，加 `-NoCommit` 不提交） | `同步框架.cmd` | `.\dev\sumeru\sync.ps1 -Update` 或 `-NoUpdate` | — |

## 约定
- `dev/launch.json`：`width`、`height`、`orientation`（`portrait`/`landscape`）、`savePrefix`（存档文件名前缀，默认项目文件夹名）。首次同步时按 `.project/project.json` 的 `screen_orientation` 生成。
- 启动：用 Maker 已安装的 UrhoXRuntime 运行 `scripts/main.lua`，PID 记在 `.tmp/local-preview.pid`。再次启动或关闭时，只关这个 PID，并校验它是 Maker 运行时，绝不按进程名批量关闭，以免误关其他游戏。启动后会从运行日志确认实际分辨率与横竖屏。
- 清存档：先关预览（避免退出时把存档写回），再删 `文档\temp\savedata` 下 `savePrefix` 开头的文件。
- 截图：运行 `scripts/dev/shot-<场景>.lua`（项目自己写，一般是设置场景后 `require("main")`），产出 `.tmp/shots/<场景>.png/.json/.log`，并打印过滤噪音后的脚本错误与 `urhox-libs` 的非法 `UI color` 洋红告警。
- UI 布局：项目的 `.ui.json` 要放在 `assets/` 下，Maker 控制台的 UI 编辑器只扫 `assets/`。`ui-check.ps1` 只读，检查三项：`scripts/` 下是否有项目布局（框架的 `scripts/sumeru/` 除外）、`assets/` 下的布局是否缺 `.meta`、以及节点里的 `color` / `*Color` 字符串属性是否是合法颜色或主题色名（防止被 `urhox-libs` 在 `Widget.Init` 里覆写成洋红 RGBA 表）；任一项有问题时提示，退出码 1。`play.ps1`、`sync.ps1` 会自动调用它，`shot.sh` 查位置与运行日志告警；都只提示，不拦。规范见 [MAKER_UI.md](../../scripts/sumeru/toolkit/uikit/MAKER_UI.md#规范)。
- Git Bash 不要用 `cmd //c 中文.cmd`（文件名会乱码），用上面的 `.sh` 入口。
- 发布物料：本地文件（`docs/publish-materials/`）、`project.json`（`assets`，有 `dc_publish_sync` 时还有 `baseFields`）、TapTap 草稿三处要一起改，只改本地会在上线时被 Maker 改回去。两张封面在 TapTap 的 `windows-exclusive` 模块，比例是 460:215 和 2:3。物料清单、换图步骤见 [publish/README.md](publish/README.md)。
- 同步后自动提交：同步器把 `scripts/sumeru/`、`dev/sumeru/` 和根目录一键脚本提交成一个本地提交，说明是「🔄 chore(sumeru): 同步框架到 <框架版本>」。只提交这些路径，项目自己的改动（包括已暂存的）原样留着；框架内容没变化就不提交；不推送，推送照旧走 Maker 构建。缺 `.meta` 的文件生成后要另外提交。不想自动提交时加 `-NoCommit`。
- 框架版本对得上：框架仓库里 `scripts/sumeru/`、`dev/sumeru/`、根目录 `*.cmd` 有没提交的改动时，同步器停下并列出文件，先在框架仓库提交、推送再同步（确实要带上加 `-AllowDirty`，提交说明和 VERSION 会标“含框架未提交的改动”）。同步后项目里的 `dev/sumeru/VERSION` 写着框架的提交号、日期和说明，几个项目用的是不是同一版一看就知道。11-23 之前同步的是框架工作区、说明却写提交号，几个项目拿到的框架说不清是哪一版。
- 框架仓库：没有时同步器从 GitHub 克隆到项目同级的 `Sumeru-TapMaker`。拉取用 HTTPS，推送地址自动设成 SSH（`git@github.com:Losomz/Sumeru-TapMaker.git`），推送不会弹 GitHub 登录窗口，前提是本机配好了 GitHub 的 SSH key。已有的仓库推送地址还是默认 HTTPS 的，同步时也会顺手改掉。
- 发布：步骤和选项定死在 `release/release.js`，照 [release/发布清单模板.md](release/发布清单模板.md) 一步步走，不再临场翻文档决定。每个游戏在 `dev/release.json` 写 appVersion 在哪、怎么跑测试。
- 数据后台：看板和事件词典由 [gamealgo/](gamealgo/README.md) 的固定模板生成，项目只写 `dev/gamealgo/game.json`（看板标题、mode、里程碑节点、最多 3 个额外字段），代码接 [TelemetryKit](../../scripts/sumeru/toolkit/telemetrykit/README.md)。
- 论坛公告：更新公告、新手教程用 `taptap-cli` 发帖，再挂到详情页「活动与公告」。发布撤不回、挂上即上线，先给用户看预览再动手。更新公告标题带 Maker 版本后两段「【更新公告】v0.N …」。流程见 [publish/论坛公告.md](publish/论坛公告.md)。
- 运行时是 GUI 程序，启动不会多出控制台；双击 `.cmd` 的黑窗口成功即关，出错才停住。
