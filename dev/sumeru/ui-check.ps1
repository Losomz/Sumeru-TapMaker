[CmdletBinding()]
param(
    # 游戏项目根目录，默认本脚本所在的项目。
    [string]$Project = "",
    # 没有问题时不输出。
    [switch]$Quiet
)

# UI 布局检查：
# 1. Maker 控制台的 UI 编辑器只扫 assets/，放在 scripts/ 下的 .ui.json 游戏能读，后台却看不到。
# 2. assets/ 下的 .ui.json 需要对应的 .meta。
# 3. 节点上的 color / *Color 字符串属性必须是合法颜色或主题色名：urhox-libs 会在 Widget.Init 里把非法字符串覆写成洋红 RGBA 表，自定义控件拿来拼接会直接报错黑屏。
# 只读，不改文件。有问题时列出清单和改法，退出码 1；没问题退出码 0。启动游戏、同步框架时会自动跑一次。
$ErrorActionPreference = "Stop"
if (-not $Project) { $Project = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$Project = (Resolve-Path -LiteralPath $Project).Path

# 返回目录下全部 .ui.json 的项目相对路径（正斜杠）；目录不存在时为空。
function Get-Layouts([string]$dir) {
    $root = Join-Path $Project $dir
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $prefix = (Get-Item -LiteralPath $root).FullName.TrimEnd('\') + '\'
    Get-ChildItem -LiteralPath $root -Recurse -File |
        Where-Object { $_.Name.EndsWith(".ui.json", [System.StringComparison]::OrdinalIgnoreCase) } |
        ForEach-Object { "$dir/" + ($_.FullName.Substring($prefix.Length) -replace '\\', '/') }
}

# urhox-libs 常见主题色名（不含 gold/green/blue/red 等任意英文颜色词，urhox-libs 不认这些词）。
$script:themeColors = @(
    "primary", "primaryHover", "primaryActive", "primaryText",
    "secondary", "secondaryHover", "secondaryActive",
    "accent", "success", "warning", "error", "danger", "info",
    "text", "textPrimary", "textSecondary", "textMuted", "textDisabled",
    "disabled", "disabledText",
    "background", "surface", "surfaceHover", "surfaceActive", "panel", "card",
    "border", "borderFocus", "divider", "overlay", "scrim", "shadow",
    "white", "black"
)

# 判断字符串是否是 urhox-libs 认可的颜色字面量或主题色名。
function Test-UiColorString([string]$value) {
    if ($value -match '^#([0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$') { return $true }
    if ($value -match '^rgba?\(\s*\d+(\.\d+)?\s*,\s*\d+(\.\d+)?\s*,\s*\d+(\.\d+)?(\s*,\s*\d+(\.\d+)?)?\s*\)$') { return $true }
    if ($value -ieq 'transparent') { return $true }
    if ($script:themeColors -ccontains $value) { return $true }
    return $false
}

# 递归扫描 UI JSON 树，收集 color / *Color 写了非法字符串的位置。
function Find-BadColors($node, [string]$file, [System.Collections.Generic.List[string]]$hits) {
    if ($null -eq $node) { return }
    if ($node -is [System.Array]) {
        foreach ($item in $node) { Find-BadColors $item $file $hits }
        return
    }
    if ($node -is [System.Management.Automation.PSCustomObject]) {
        $type = if ($node.PSObject.Properties['type']) { [string]$node.type } else { "" }
        $id = if ($node.PSObject.Properties['id']) { [string]$node.id } else { "" }
        $label = if ($type -and $id) { "$type#$id" } elseif ($type) { $type } elseif ($id) { "#$id" } else { "node" }
        foreach ($prop in $node.PSObject.Properties) {
            if (($prop.Name -ceq 'color' -or $prop.Name -cmatch 'Color$') -and ($prop.Value -is [string])) {
                if (-not (Test-UiColorString $prop.Value)) {
                    $hits.Add("$file ($label) $($prop.Name) = `"$($prop.Value)`"")
                }
            } elseif ($prop.Value -is [System.Array] -or $prop.Value -is [System.Management.Automation.PSCustomObject]) {
                Find-BadColors $prop.Value $file $hits
            }
        }
    }
}

# 框架自己的布局（scripts/sumeru/，如 toast）随框架同步，项目不改，不算放错。
$misplaced = @(Get-Layouts "scripts" | Where-Object { $_ -notlike "scripts/sumeru/*" })
$layouts = @(Get-Layouts "assets")
$noMeta = @($layouts | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Project "$_.meta")) })
$badColors = New-Object 'System.Collections.Generic.List[string]'
$badJson = New-Object 'System.Collections.Generic.List[string]'
foreach ($rel in @($layouts + $misplaced)) {
    $full = Join-Path $Project ($rel -replace '/', '\')
    try {
        $raw = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8)
        $doc = $raw | ConvertFrom-Json
        Find-BadColors $doc $rel $badColors
    } catch {
        $badJson.Add("$rel : $($_.Exception.Message)")
    }
}

if ($misplaced.Count -gt 0) {
    Write-Warning "以下 $($misplaced.Count) 份 UI 布局放在 scripts/ 下，Maker 控制台的 UI 编辑器看不到（它只扫 assets/）："
    $misplaced | ForEach-Object { Write-Host "  $_" }
    Write-Host "  改法：连同 .meta 用 git mv 平移到 assets/ 下同一相对路径，资源路径不变，代码不用改。"
    Write-Host "  例：scripts/game/ui/panels/home/home.ui.json -> assets/game/ui/panels/home/home.ui.json"
    Write-Host "  说明见 scripts/sumeru/toolkit/uikit/MAKER_UI.md"
}
if ($noMeta.Count -gt 0) {
    Write-Warning "以下 $($noMeta.Count) 份 UI 布局缺少 .meta，请用 Maker MCP generate_resource_meta 生成（不要手写 UUID）："
    $noMeta | ForEach-Object { Write-Host "  $_" }
}
if ($badJson.Count -gt 0) {
    Write-Warning "以下 $($badJson.Count) 份 UI 布局 JSON 解析失败："
    $badJson | ForEach-Object { Write-Host "  $_" }
}
if ($badColors.Count -gt 0) {
    Write-Warning "以下 $($badColors.Count) 处 UI 布局的 color / *Color 属性写了非颜色字符串，urhox-libs 会在 Widget.Init 里覆写成洋红 RGBA 表（自定义控件拿去拼字符串会直接报错黑屏）："
    $badColors | ForEach-Object { Write-Host "  $_" }
    Write-Host "  改法：真正传颜色时写 #RRGGBB / rgba(...) / RGBA 数组或主题色名；自定义控件传款式或配色名请改用 tone、variant 等非 *Color 属性名。"
    Write-Host "  说明见 scripts/sumeru/README.md「踩坑速查」"
}
if ($misplaced.Count -gt 0 -or $noMeta.Count -gt 0 -or $badJson.Count -gt 0 -or $badColors.Count -gt 0) { exit 1 }
if (-not $Quiet) { Write-Host "UI 布局检查通过：assets/ 下 $($layouts.Count) 份，scripts/ 下没有项目布局，color/*Color 属性合规" }
exit 0
