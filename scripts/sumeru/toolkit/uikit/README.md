# UIKit

入口为 `require("sumeru.toolkit.uikit.UIKit")`，负责 JSON 面板、宿主和组件生命周期。以下经验属于 UrhoX UI / NanoVG 绘制层，可随框架迁移到其他项目；不是对引擎参考库的修改。

## 接入配置

JSON 放在 `assets/ui/`，Lua Controller 放在 `scripts/ui/`，两者采用相同的相对路径即可使用下方默认配置。Maker 后台不扫描 `scripts/`；旧项目迁移、不同路径的适配及编辑器预览限制见 [Maker UI 目录与迁移说明](MAKER_UI.md)。

框架不引用任何业务模块。项目在注册面板前调用一次 `Configure`，把宿主判定、路径约定和项目控件注入进来：

```lua
local UIKit=require("sumeru.toolkit.uikit.UIKit")
local Components=require("sumeru.toolkit.uikit.ComponentRegistry")

UIKit:Configure({
 host=function(app) return app.inGame and "game" or "main" end, -- 当前业务宿主 Shell 名
 allows=function(def,app) return true end,                      -- 面板在当前阶段是否允许出现
 panelRoot="ui/panels",          -- 面板与 Shell：<root>/<key>/<key>.ui.json，控制器 ui.panels.<key>.<key>
 componentRoot="ui/components",  -- 未登记组件按 <root>/<slug>/<slug>.ui.json 查找
 shellComponents={game={"FrameworkButton","MyButton"}},           -- 各 Shell 预加载的组件
})
-- 项目自己的控件：Lua Widget 用 RegisterWidget，JSON 组件用 RegisterTemplate（均为首次使用时才加载）。
Components:RegisterWidget("MyButton",function() return require("ui.MyButton") end)
Components:RegisterTemplate("Card","ui/components/card/card.ui.json","ui.components.card.card")

UIKit:RegisterPanel("home",{shell="main",layer=UIKit.Layers.Page})
UIKit:Attach(app,metrics)
```

| 字段 | 默认 | 说明 |
|---|---|---|
| `host(app)` | 始终 `"main"` | 返回当前宿主 Shell 名，变化时卸载旧 Shell 与其页面 |
| `allows(def,app)` | 始终允许 | 面板在当前阶段是否允许打开、显示和保留缓存 |
| `panelRoot` | `ui/panels` | 未显式写 `template`/`controller` 的面板和 Shell 按此推导路径 |
| `componentRoot` | 不设 | 不设时未登记组件直接报错 |
| `shellComponents` | `{}` | 按 Shell 名列出预加载组件 |
| `toast` | 不设（默认样式） | 内置提示的底图、文字和样式覆盖；`false` 关闭内置提示，见 [通用提示 Toast](#通用提示-toast) |
| `sliceSeams` | 开 | `false` 不装九宫格接缝修正，见 [九宫格内部出现细线](#九宫格内部出现细线) |
| `imageBudget` | 160 | 图片显存预算（MB）；`false` 不装，见 [图片显存预算](#图片显存预算) |

- 框架内置控件只有 `FrameworkButton`、`FrameworkToggle`、`FrameworkScrollView`。
- `Configure` 必须在 `RegisterPanel` 之前调用；配置在 `Destroy` 后保留。
- App 约定：`app.dirty` 为真时下一帧刷新全部可见页面；`metrics(app)` 返回 `w,h,vw,vh,map,capsule,background`。
- 画面框整屏高、水平居中，UIKit 不处理安全区。面板要让开刘海、摄像头或手势条时，自己用 `require("sumeru.toolkit.uikit.SafeArea").Insets()` 取四边距离，加到对应控件上。

项目需要为所有 JSON 控件注入统一外观时，可调用 `require("sumeru.toolkit.uikit.Json").SetWidgetInitializer(fn)`。回调接收 Widget，在每次加载模板时遍历执行，包含动态条目的控件；不设置时保持默认行为。业务布局仍保存在 JSON 中。

> **自定义 `Widget:Extend` 控件属性约束**：`urhox-libs` 会在 `Widget.Init` 里校验并覆写所有控件上的 `color` / `*Color` 字符串属性（非合法颜色或主题色名会被改成洋红 RGBA 表）。自定义控件传递皮肤/样式名（如 `"gold"`、`"green"`）时请改用 `tone`、`variant` 等非 `*Color` 属性名；如需兼容旧属性，必须在调用 `Widget.Init(self, props)` 前取出并清空 `props.color`。`dev/sumeru/ui-check.ps1` 会静态检查 `.ui.json`，`shot.sh` 会拦截运行日志里的洋红告警。

## 面板栈

页面、弹窗、小弹窗都是面板，区别只在登记时的几个字段。没写 `visible` 的面板都放在框架的一份有序列表里，从底到顶就是画面顺序。项目不要自己再记一份页面或弹窗列表。

**面板的几种写法**

| 写法 | 登记 | 说明 |
|---|---|---|
| 整页 | `{shell="main",layer=UIKit.Layers.Page}` | 切场景时用 `Open(key,props,{close="all"})` 换掉全部 |
| 弹窗 | `{shell="overlay",layer=UIKit.Layers.Popup,modal=true}` | `modal` 吞掉点击，暗底是布局根节点自己的背景 |
| 缓存页 | 再加 `keepMounted=true`，可加 `scope=function(app) … end` | 关掉后实例留着、藏起来，下次打开重新 `Show`；scope 变了就销毁 |
| 常驻 | 写 `visible=function(app,kit) … end` | HUD、引导、加载遮罩这类按状态显示的，不进栈，`Open` 打不开 |

**接口**

| 接口 | 说明 |
|---|---|
| `Open(key,props,opts)` | 压到自己那一层的最上面。默认不关别的，底下的照样显示。`opts.close` 决定先关谁，见下表。没注册、是常驻面板或 `allows` 不允许时返回 false |
| `Close(key)` | 关掉这个，不管它在第几层，上下的不动；不传 key 关最上面那个。返回是否关掉了 |
| `CloseAll(filter)` | 关掉全部；`filter` 可以是层号、key、key 列表或 `function(entry)`，只关满足的。返回关了几个 |
| `CloseAbove(key)` | 关掉 key 上面叠的全部，回到它 |
| `Toggle(key,props,opts)` | 开着就关，没开就开 |
| `Top(layer)` | 最上面那个的 key 和参数；传 layer 只看这一层；栈空返回 nil |
| `Has(key)` | 在不在栈里（不一定在最上面） |
| `Props(key)` | 打开参数和打开序号 `props,seq`（每打开一次加一）；不在栈里返回 `{},0`。控制器 `Show(ctx)` 里的 `ctx.pageProps` 也是这份参数 |
| `Count(layer)` | 栈里有几个；传 layer 只数这一层 |
| `Stack()` | 整个栈的副本 `{key,layer,seq,props}[]`，从底到顶，用来溯源、写测试 |
| `IsOpen(key)` | 是否正在显示（常驻面板按 visible 算） |

| `opts.close` | 先关掉 |
|---|---|
| 不传 / `"none"` | 不关，直接叠上（默认） |
| `"top"` | 最上面那个（换掉它） |
| `"all"` | 全部 |
| `"layer"` | 和它同一层的 |
| `"key"` / `{"a","b"}` | 这几个 |
| `function(entry)` | 返回 true 的（entry 有 `key,layer,seq,props`） |

**规则**
- 层是硬分档：同一层里后开的盖在先开的上面，高层永远在低层上面。`Top()` 就是画面最上面那个。框架给顶层实例设 `zIndex = layer*100 + 在本层的位置`，常驻面板为 `layer*100`。
- 被盖住的面板照样挂着、照样 `Refresh` / `Update`，不藏也不销毁；点击被上面 modal 的根挡住。上面那层里点了按钮，回调改的是底下活着的控制器，关掉上面那层就看到结果，不用为“露出来重画”写补丁。
- 同一个 key 只有一份：再打开挪到最上面、换新参数，并销毁旧实例重挂模板再 `Show`（缓存页只重新 `Show`）。所以同一帧里先关再开同一个面板也会按新参数重画。
- 参数表原样存、不复制，缓存页可以用 `self.openProps~=props` 判断是不是新打开。
- `allows` 不再允许的条目在下一次 `Flush` 时自动拿掉。
- 每次打开、关闭都打一行栈轨迹：`[UI] open confirm => home > storage > confirm`。
- 每次压栈派发 `sumeru.ui.opened`（key, props），每次拿掉派发 `sumeru.ui.closed`（key），关全部、`CloseAbove`、`allows` 拿掉也逐个派发。
- 逻辑复杂、要单独控制的（比如切场景先过加载关卡、工具页互相顶掉、设置页记住从哪来），在项目自己的门面里用上面的接口组合实现，框架不加特例。

**自动弹出的面板用事件触发**：不是玩家点按钮打开的（结算、全灭、离线收益……），不要在 update 里看状态决定开不开。业务动作做完、状态落定之后发一个事件，在监听里打开：

```lua
-- 业务：一局打完
arch.events:Fire("run.over",res)
-- 监听（启动时注册一次）
arch.events:On("run.over",app,function(res) UIKit:Open("battle",{res=res}) end)
```

- 用 `Fire` 当场派发：面板在动作返回前就已经进栈，后面的代码和测试可以直接读 `Top()`。
- 玩家在面板里点按钮（关闭、复活、选一项），直接调 `Close` / `Open`，不用绕事件。
- 重进某个页面要补回弹窗（读档后停在待选阶段）时，监听 `sumeru.ui.opened` 判断是不是那个页面，再按当前状态发一次对应事件。

**旧接口对照**（已删除）

| 旧 | 新 |
|---|---|
| `OpenPage(key,props)` | `Open(key,props,{close=…})`，换掉旧页面要自己写 close |
| `Close(key)`（只认当前页） | `Close(key)`，栈里哪一层都行 |
| `SetPageVisible` / `CurrentPage` / `PageProps` | `Open`/`Close` / `Top()` / `Props(key)` |
| `OpenPopup` / `ClosePopup` / `ClearPopups` | `Open` / `Close` / `CloseAll(UIKit.Layers.Popup)` |
| `TopPopup` / `HasPopup` / `PopupProps` | `Top(UIKit.Layers.Popup)` / `Has` / `Props` |
| `SetPhaseResolver` + `Layers.PhasePage` | 常驻面板：`visible=function(app) return 阶段(app)==key end` |
| `SyncPhasePage` | 不用调，`Flush` 自动拿掉不允许的 |
| 被盖住的弹窗隐藏、露出来重建 | 被盖住的照样显示，不重建 |

**老项目迁移**
1. 删掉项目自己的页面、弹窗列表。门面方法（`Go` / `Popup` / `TopPopup` / `PopupProps` …）改成转调上面的接口。
2. 栈顶判断写的 `visible` 删掉，变成栈上面板；按游戏状态显示的留着当常驻面板。
3. “有没有弹窗盖着”的判断用 `Top(UIKit.Layers.Popup)` 或 `Count(UIKit.Layers.Popup)`，不要用 `Top()`（页面也在栈里）。
4. 原来靠“被盖住就销毁、露出来重建”刷新的面板，确认上面那层改完数据后底下画面是对的。

## 通用提示 Toast

框架内置一条通用提示。它在 `Attach` 时自动注册为面板 `sumeru-toast`，挂在 overlay 宿主的 Toast 层，所以项目里必须有 overlay 宿主。业务调用 `UIKit:ShowNotice(text,duration)` 即可，不用自己写提示面板。

- 第三个参数 `color` 可选，只改这一条的字色，例如好消息绿、坏消息红：`UIKit:ShowNotice("+¥30",nil,{90,120,60,255})`。不传就用皮肤字色。

**由框架负责，配置改不了**：
- 量文字、折行，底板随行数长高并居中；
- 几条可以同时在：新的排在最下面，各自计时消失，满了先挤掉最早的；一样的字不另起一条，移到最下面重新计时；
- 不传时长时按字数定时长；
- 提示不拦截点击。

**默认样式**（`style` 中的键）：

| 项 | 默认 |
|---|---|
| 字号 `fontSize` / 行高 `lineHeight` | 16 / 1 倍 |
| 内边距 `padX` / `padY` | 左右 16，上下 10 |
| 宽度 `minWidth` / `maxWidth` / `margin` | 短字收窄，最窄 160；最宽取 min(屏宽 − 2×24, 400)，超出就折行 |
| 高度 `minHeight` / `warnLines` | 随行数长高，最矮 48。不限行数，不裁字；超过 3 行时日志提醒文案太长 |
| 位置 `anchorY` | 水平居中，底板中心在屏高 42% 处，多出的行上下对称长 |
| 动画 `fadeIn` / `fadeOut` / `rise` | 淡入 0.15 秒并上移 12，淡出 0.3 秒再上移 24 |
| 时长 `minDuration` / `maxDuration` | 不传时长时取 1.2 + 0.12×字数，限制在 2～5 秒 |

默认外观是深色半透明底、2 像素描边，文字用主题默认字体、浅米色。

**在初始化时覆盖**：写在 `Configure` 的 `toast` 字段里。`background`、`text` 整组替换默认外观，`style` 只覆盖写到的项：

```lua
UIKit:Configure({ ...,
 toast={
  background={image="image/ui/toast.png",slice={20,20,20,20}}, -- 常用：九宫格底图，切片按上、右、下、左写图片像素
  text={font="sans",color={244,227,189,255}},                  -- 常用：字体和字色
  style={fontSize=18,anchorY=.3},                              -- 少用：只改写到的项
 },
})
```

- 不传底图时，`background` 可写 `color`、`borderColor`、`borderWidth`、`borderRadius`，用纯色底。
- `toast=false` 关闭内置提示。

**老项目迁移**：项目如果自己在 Toast 层注册过提示面板，同步框架后会同时弹出两条提示。删掉自己的面板及其 `.meta`，把外观写进 `toast`；暂时不迁移就传 `toast=false`。

布局 `toast/toast.ui.json` 是框架内部文件，放在 `scripts/` 下。游戏能加载它，但它不会出现在 Maker 后台的 UI 文档列表里。项目不要改这个文件。

## 按钮动效 pop

`components/Controls.lua` 里的框架按钮默认是 lift：悬停时往上抬一点，不放大。想要“悬停放大、按下缩小、松手回弹”，用可选的 pop。不开就不变，已有项目同步后照旧。

**框架按钮**：传 `motion="pop"`，倍数可以单独改：

```lua
local Controls=require("sumeru.toolkit.uikit.components.Controls")
local btn=Controls.Button{text="出发",motion="pop",hoverScale=1.06,onClick=go}
```

**不是 Button 的控件**（Panel 拼的按钮、卡片、拖拽块、和画面分开的点击区）：在建控件之前把 props 交给 `Controls.Pop`：

```lua
local visual=UI.Panel{flexGrow=1,pointerEvents="none",children=kids}   -- 放大的那一层
local hit=UI.Panel(Controls.Pop({width=200,height=56,onClick=go,children={visual}},{target=visual}))
```

- `target`：放大哪个控件，可以是控件本身，也可以是 `function(w) return 控件 end`；不传就放大控件自己。点击区和画面分开时指向画面那一层，点击区就不跟着变大变小，按在边上也不会一缩就滑出去。
- `hoverScale` / `pressedScale`：覆盖默认的 1.05 / 0.95；`disabled=true` 只关动效，点击照常。
- 放大以 `target` 自己的 `transformOrigin` 为中心（默认居中）；它原本有 `scale` 时按原值再乘。
- 只有鼠标移进来才算悬停，手机上只有按下缩小、松手回弹；只认主键；移开或取消回到原大小。
- 原有的 `onPointerEnter/Leave/Down/Up/Cancel` 照常调用；原来没有 `onPointerDown/Up` 时照旧往父控件冒泡，滚动和拖拽不受影响。
- 参数在 `Controls.Motion.pop`：悬停 1.05、按下 0.95；悬停 0.12 秒、按下 0.07 秒、松手 0.22 秒带一点回弹（`easeOutBack`）。

## 文字自适应底板

内置 Toast 已经用 `TextFit` 处理了自适应。项目自己的气泡、提示条这类「底板 + 一段文字」的控件，用固定宽高时文字一长就会被裁掉。`TextFit` 按实际文字算出底板尺寸，字号不变：

```lua
local TextFit=require("sumeru.toolkit.uikit.TextFit")
local cache={}
local w,h=TextFit.Apply(bubble,label,text,{
 fontSize=15,fontFamily="my-font",lineHeight=1.2,  -- 与 Label 的字体参数保持一致
 maxWidth=300,minWidth=140,minHeight=46,padX=12,padY=6,
},cache)
bubble:SetStyle({left=(screenW-w)/2})  -- 用返回的宽高定位
```

- 单行放得下（文字宽 + 左右内边距 ≤ `maxWidth`）时底板收窄到文字宽度；放不下时按 `maxWidth` 换行，底板随行数增高。
- 结果不小于 `minWidth`/`minHeight`；文字 Label 绝对定位在底板内，必须设 `whiteSpace="normal"` 才能折行。
- 测量与 Label 渲染共用 `UI.MeasureTextFit`。同一个 `cache` 下文字不变时只命中缓存，可以每帧调用；字体晚于首帧加载完成时会自动重测。
- 只要尺寸不改控件时用 `TextFit.Measure(text,opt,cache)`，返回 `width,height,textWidth,textHeight,wrapped`。
- 底板带 `scale` 变换时，传入未缩放的设计尺寸，返回值再乘缩放系数用于定位。

## 九宫格内部出现细线

### 现象和原因

图片本身没有线，拉伸后沿切片边界出现极细、断续的线，颜色可能随背后的场景变化。

当前官方 `Widget:RenderSlicedImage` 分别用九个矩形绘制各块图片。开启几何边缘抗锯齿时，每块的边缘都可能形成半透明过渡；内部接缝两侧的覆盖不足，便会透出后面的画面。缩放、小数坐标可能影响它的明显程度，但不能仅凭这些现象断言原因。

2026-10-18 的 360×640 本地实机对照中，同一炮台面板、同一图片、同一布局下：

- 官方默认绘制可复现右侧切片接缝。
- 仍调用官方九宫格，仅关闭该次绘制的几何边缘抗锯齿后，接缝消失；对应空白区域的像素恢复为底板纯色。
- 整图绘制也没有该接缝，但会改变边角拉伸效果，因此不作为九宫格的默认替代。

这个结论针对已复现的内部接缝，不代表所有细线都来自九宫格，也不足以认定所有引擎版本都有同样问题。

### 默认处理：UIKit 挂接时统一装上（SliceSeams）

全局抗锯齿保持开启，只在切片绘制里局部关闭。`UIKit:Attach` 默认调用 `SliceSeams.Install()`：在 `Widget` 类上包一层 `RenderSlicedImage`，保留官方切片算法，`nvgSave` → `nvgShapeAntiAlias(nvg,0)` → 原方法 → `nvgRestore`。所有 `backgroundFit="sliced"` 的控件（JSON 面板、Button、Modal、Toast 等）最后都走这个方法，子类继承而不另写，所以包一次就全盖住；整图、圆角、矢量不受影响。

2026-11-22 scavenger-diary 发现所有九宫格都有这条线，原来逐个实例包装的做法改为框架统一装上。不想要时 `Configure{sliceSeams=false}`；只想修个别控件，仍可在实例上包：

```lua
local Panel=require("urhox-libs/UI/Widgets/Panel")
local raw=Panel.RenderSlicedImage -- 装了 SliceSeams 后这里已经是包过的版本
sheet.RenderSlicedImage=function(widget,nvg,...) nvgSave(nvg);nvgShapeAntiAlias(nvg,0);raw(widget,nvg,...);nvgRestore(nvg) end
```

不要改只读的 `urhox-libs/` 参考副本，运行时可能加载内置的另一份；补丁打在运行时 `require("urhox-libs/UI").Widget` 上。

`nvgSave` / `nvgRestore` 必须成对使用；不要在结束时直接写 `nvgShapeAntiAlias(nvg,1)`，因为调用前的状态未必是开启。该开关控制几何路径边缘，不是文字抗锯齿、纹理过滤或引擎 MSAA 的总开关。局部关闭也可能使贴图外围的几何边缘更硬，应检查实际尺寸下的外轮廓。

全局 UI 默认保持抗锯齿，避免圆角、斜线和矢量图形变得生硬。若做全局对照，必须在每帧 `nvgBeginFrame` 之后设置；只在初始化时设置会被新帧重置。对照结束后移除临时覆盖。

### 分段场景背景与九宫格分开处理

同一背景分成多段、由多个 `overflow="hidden"` 容器裁剪时，裁剪边缘或各段布局取整也可能造成接缝。这不是官方九宫格。仅关闭图片路径的抗锯齿不一定能消除裁剪边缘。

需要保持分区伸缩时，可在单一背景控件内按共享边界连续绘制各段纹理，局部关闭几何边缘抗锯齿，并保留原有源图坐标、分区比例和整体父级裁剪。不要通过整图任意拉伸掩盖问题。这个方案仍需单独实机确认，不能借用九宫格的验证结论。

### 排查顺序

1. 检查原图、实际切片参数和当前运行时的绘制实现；区分素材线条、路径接缝和裁剪接缝。
2. 确认当前窗口确实加载了修改后的代码。预览工具报告的会话可能与项目独立启动脚本的进程不同，应核对实际进程和日志。
3. 保持图片和布局一致，对照默认绘制、局部关闭抗锯齿、整图绘制；读取引擎截图，必要时比较接缝像素。静态图片拼接不能证明运行时已经修复。
4. 保留验证有效的最小修复，恢复全局绘制状态，按项目约定清理临时测试产物。没有画面证据时明确标记尚未确认。

## 图片显存预算

### 现象和原因

UI 库的 `ImageCache` 按路径缓存 nanovg 图片，只建不删；项目自己用 `nvgCreateImage` 建的缓存通常也一样。场景背景、房子面板一张就是几 MB，玩得越久、去过的地方越多，显存越大，手机上先卡、再被系统杀掉，而 Lua 内存一直很平，很难从日志看出来。拾荒日记走遍 137 个房间和 7 套房子，攒到 491 张、563 MB，一张没放。

### 默认处理：UIKit 挂接时统一装上（ImageBudget）

`UIKit:Attach` 默认调用 `ImageBudget.Install(160)`：

- 包住 `ImageCache.Get`，每次取图记下这一帧用过它。UI 控件每帧按路径取图、不留句柄，释放后下次取会自动重新加载。
- 每 30 帧看一次：总量超过预算，就把最久没画过、且至少 120 帧没用过的图删掉，删到预算的 85%。还在画面上的图一律不删，画面需要多少就占多少。
- 每 5 分钟往日志打一行 `[ImageBudget] 现状 图片 N 张 X MB（预算 160 MB）Lua Y MB`，释放时也打一行，玩家反馈日志里能直接看到内存曲线。
- 代价：回到很久没去的地方，那几张图要重新读一次。

预算在 `UIKit:Configure({imageBudget=200})` 里改，`false` 不装。

### 项目自建的 nanovg 图片缓存

自己用 `nvgCreateImage` 按路径缓存的，改成每次画的时候取：

```lua
local ImageBudget=require("sumeru.toolkit.uikit.ImageBudget")
local image=ImageBudget.Image(path,NVG_IMAGE_GENERATE_MIPMAPS) -- 按 path 缓存，计入预算
```

同一张图全局只有一个句柄，UI 库的 `ImageCache` 也从这张表取。引擎按路径复用句柄又不数引用，以前同一张图按不同 flags 建两份，放掉一份、另一份就变白块；现在要的 flags 多了就删旧的重建一份。

返回的句柄只在当帧用，别存进字段里下一帧再用：被释放后那个句柄就失效了。

### 没下完的图

边玩边下的项目里，图片文件还没下到本地时，`nvgCreateImage` 会拿引擎的白色占位建图。缓存把这张白图存住以后，真图下完也换不回来，只有等它被预算放掉再取才会好，所以表现为“退出再进时好时坏”。拾荒日记加载页等满 20 秒放行后，玩家种的菜就这样变成了白块。

`ImageBudget` 建图前先问 `ImageBudget.backend.exists(path)`（默认 `cache:Exists`）：

- 在本地：照常建图，并记下这条路径，以后不再查。
- 不在本地：这帧返回 0（调用方本来就要跳过 `<=0` 的句柄），发一次 `cache:DownloadResource`。下载中再取不重复发；下完等 `SETTLE_FRAMES`（2 帧）再建；失败隔 `RETRY_FRAMES`（180 帧）再发。
- 下载回调说成功、本地却还查不到：继续等落盘，等满 `RETRY_FRAMES` 还没有就重下，不拿占位图建。
- UI 库的 `ImageCache.Get` 也包了同样的检查。日志里会有 `[ImageBudget] 图还没下到本地，先不画、去下` 这一行（同一张只打前 3 次）。

测试或本机模拟慢下载时，用 `ImageBudget.UseBackend({exists=...,download=...})` 换掉下载后端，传 `nil` 换回引擎的；`ImageBudget.Waiting(path)` 查一张图在不在等（loading / done / failed）。
