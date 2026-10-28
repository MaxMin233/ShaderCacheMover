<#
.SYNOPSIS
    构建 ShaderCacheMover.exe（IExpress 单文件自解压包）

.DESCRIPTION
    用 Windows 自带的 IExpress 把以下文件打包成一个可双击运行的 EXE：
        ShaderCacheMover.ps1  —— 主程序（图形界面）
        launcher.bat          —— 自提权启动器
        handle64.exe          —— Sysinternals Handle（进程占用检测）

    选用 IExpress 而非 PS2EXE 的原因：PS2EXE 产物在部分执行策略受限的机器上会
    触发 0xC0000005 崩溃；IExpress 是 Windows 原生组件，不依赖 PowerShell 宿主初始化。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\build.ps1
#>
[CmdletBinding()]
param(
    [string]$OutName = 'ShaderCacheMover.exe'
)

$ErrorActionPreference = 'Stop'
$root    = $PSScriptRoot
$srcFile = Join-Path $root 'src\ShaderCacheMover.ps1'
$distDir = Join-Path $root 'dist'
$stage   = Join-Path $distDir '_stage'
$outExe  = Join-Path $distDir $OutName
$sedFile = Join-Path $distDir 'build.sed'

Write-Host '=== ShaderCacheMover 构建 ===' -ForegroundColor Cyan

# 1) 准备 staging
if (Test-Path $stage) { try { [System.IO.Directory]::Delete($stage, $true) } catch {} }
New-Item -ItemType Directory -Path $stage -Force | Out-Null

# 源码：规范为 UTF-8 BOM 后复制
$text = [System.IO.File]::ReadAllText($srcFile, [System.Text.Encoding]::UTF8)
[System.IO.File]::WriteAllText((Join-Path $stage 'ShaderCacheMover.ps1'), $text, (New-Object System.Text.UTF8Encoding($true)))
Write-Host '[1/4] 源码已放入 staging（UTF-8 BOM）' -ForegroundColor Cyan

# 启动器：用 .ps1 而非 .bat，避免 IExpress 用 16 位 Command.com 去包装 .bat 导致
# “系统找不到指定的文件”（64 位 Windows 没有 command.com）
$launcher = @'
$ErrorActionPreference = "SilentlyContinue"
$src    = $PSScriptRoot
$runDir = Join-Path $env:LOCALAPPDATA "ShaderCacheMover_run"
New-Item -ItemType Directory -Path $runDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $src "ShaderCacheMover.ps1") -Destination $runDir -Force
if (Test-Path (Join-Path $src "handle64.exe")) {
    Copy-Item -LiteralPath (Join-Path $src "handle64.exe") -Destination $runDir -Force
}
$target = Join-Path $runDir "ShaderCacheMover.ps1"
Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList @(
    "-NoProfile","-STA","-ExecutionPolicy","Bypass","-WindowStyle","Hidden","-File",$target
)
'@
[System.IO.File]::WriteAllText((Join-Path $stage 'launcher.ps1'), $launcher, (New-Object System.Text.UTF8Encoding($true)))
Write-Host '[2/4] 启动器已生成' -ForegroundColor Cyan

# Handle 工具
$handleSrc = Join-Path $root 'tools\handle64.exe'
if (Test-Path $handleSrc) {
    Copy-Item $handleSrc (Join-Path $stage 'handle64.exe') -Force
    Write-Host '[3/4] handle64.exe 已就位' -ForegroundColor Cyan
} else {
    Write-Warning '[3/4] 未找到 tools\handle64.exe，EXE 将使用备用进程名单'
}

# 2) 生成 IExpress SED
if (Test-Path $outExe) { try { [System.IO.File]::Delete($outExe) } catch {} }
$files = @(Get-ChildItem $stage -File | Select-Object -ExpandProperty Name)
$strings = @()
$entries = @()
for ($i = 0; $i -lt $files.Count; $i++) {
    $strings += ('FILE{0}={1}' -f $i, $files[$i])
    $entries += ('%FILE{0}%=' -f $i)
}

$sed = @"
[Version]
Class=IEXPRESS
SEDVersion=3

[Options]
PackagePurpose=InstallApp
ShowInstallProgramWindow=0
HideExtractAnimation=1
UseLongFileName=1
InsideCompressed=0
CAB_FixedSize=0
CAB_ResvCodeSigning=0
RebootMode=N
InstallPrompt=
DisplayLicense=
FinishMessage=
TargetName=$outExe
FriendlyName=Shader Cache Mover
AppLaunched=powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File launcher.ps1
PostInstallCmd=<None>
AdminQuietInstCmd=
UserQuietInstCmd=
SourceFiles=SourceFiles

[Strings]
$($strings -join "`r`n")

[SourceFiles]
SourceFiles0=$stage\

[SourceFiles0]
$($entries -join "`r`n")
"@
[System.IO.File]::WriteAllText($sedFile, $sed, [System.Text.Encoding]::Default)

# 3) 调用 IExpress
Write-Host '[4/4] 调用 IExpress 打包...' -ForegroundColor Cyan
$iexpress = Join-Path $env:SystemRoot 'System32\iexpress.exe'
& $iexpress /N /Q $sedFile
Start-Sleep -Seconds 2

if (Test-Path $outExe) {
    $size = [math]::Round((Get-Item $outExe).Length / 1KB, 0)
    Write-Host ''
    Write-Host ("构建成功: {0}  ({1} KB)" -f $outExe, $size) -ForegroundColor Green
} else {
    throw '构建失败：未生成 exe，请检查 IExpress 是否可用。'
}
