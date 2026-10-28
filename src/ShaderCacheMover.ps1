<#
.SYNOPSIS
    NVIDIA 着色器缓存搬家工具 (ShaderCacheMover)

.DESCRIPTION
    把 NVIDIA 的三个着色器缓存目录迁移到其他磁盘，并用 NTFS junction 在原位置
    建立链接，使游戏与驱动完全无感知。同时支持一键恢复为 C 盘本地目录。

    迁移对象：
      %LOCALAPPDATA%\NVIDIA\DXCache               DirectX 游戏着色器缓存
      %USERPROFILE%\AppData\LocalLow\NVIDIA\DXCache   LocalLow 缓存
      %LOCALAPPDATA%\NVIDIA\GLCache               OpenGL 游戏着色器缓存

.PARAMETER Headless
    无界面自检模式：初始化完成后输出诊断信息并退出，用于 CI / 构建验证。

.NOTES
    Author  : max
    Version : 1.0.0
    License : MIT
    需要    : Windows 10/11, PowerShell 5.1+, 管理员权限（迁移/恢复时）
#>
[CmdletBinding()]
param(
    [switch]$Headless
)

$ErrorActionPreference = 'Continue'

$script:AppName    = 'ShaderCacheMover'
$script:AppTitle   = 'NVIDIA 着色器缓存搬家工具'
$script:AppVersion = '1.0.0'
$script:WLR        = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$script:SVC        = @('NVDisplay.ContainerLocalSystem','NvContainerLocalSystem','FvSvc')
$script:Busy       = $false

# ---------- 路径解析：兼容 .ps1 直接运行 与 PS2EXE 编译后的 .exe ----------
function Resolve-ToolDir {
    if ($PSScriptRoot) { return $PSScriptRoot }
    try {
        $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($exe) { return (Split-Path -Parent $exe) }
    } catch {}
    try {
        if ($MyInvocation.MyCommand.Path) { return (Split-Path -Parent $MyInvocation.MyCommand.Path) }
    } catch {}
    return (Get-Location).Path
}

$script:ToolDir   = Resolve-ToolDir
# 兼容两种布局：仓库结构 tools\handle64.exe 与 IExpress 单文件包内的平铺布局
$script:HandleExe = $null
foreach ($cand in @((Join-Path $script:ToolDir 'tools\handle64.exe'), (Join-Path $script:ToolDir 'handle64.exe'))) {
    if (Test-Path -LiteralPath $cand) { $script:HandleExe = $cand; break }
}
if (-not $script:HandleExe) { $script:HandleExe = Join-Path $script:ToolDir 'tools\handle64.exe' }

# ---------- 通用函数 ----------
function Format-Size([double]$bytes) {
    if ($bytes -le 0) { return '0 MB' }
    if ($bytes -ge 1GB) { return ('{0:N2} GB' -f ($bytes / 1GB)) }
    if ($bytes -ge 1MB) { return ('{0:N1} MB' -f ($bytes / 1MB)) }
    return ('{0:N0} KB' -f ($bytes / 1KB))
}

function Get-CacheDefs {
    return @(
        [pscustomobject]@{ Key = 'DXCache';  Label = 'DXCache  (DirectX 游戏)'; Src = (Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache');       Sub = 'DXCache' },
        [pscustomobject]@{ Key = 'LocalLow'; Label = 'DXCache  (LocalLow)';     Src = (Join-Path $env:USERPROFILE 'AppData\LocalLow\NVIDIA\DXCache'); Sub = 'LocalLow_DXCache' },
        [pscustomobject]@{ Key = 'GLCache';  Label = 'GLCache  (OpenGL 游戏)';  Src = (Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache');       Sub = 'GLCache' }
    )
}

function Get-LocalSize($path) {
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    $it = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if ($it -and $it.LinkType -eq 'Junction') { return 0 }
    $s = (Get-ChildItem -LiteralPath $path -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($null -eq $s) { return 0 }
    return [double]$s
}

# 若缺少 Sysinternals Handle，退化为按已知进程名匹配
$script:FallbackProcs = @(
    'explorer','NVIDIA Overlay','nvsphelper64','lghub_system_tray','lghub_agent',
    'SystemSettings','msedge','chrome','QQ','steamwebhelper','steam',
    'asus_framework','wetype_renderer','wetype_update','WorkBuddy'
)

function Get-Holders($src) {
    $pids = @()
    if (Test-Path $script:HandleExe) {
        try {
            & $script:HandleExe -accepteula -a -nobanner NVIDIA 2>&1 | ForEach-Object {
                $line = "$_"
                if ($line -match 'pid:\s*(\d+)\s+type:\s*File\s+[0-9A-Fa-f]+:\s+(.+)$') {
                    $procId = [int]$matches[1]
                    $hpath  = $matches[2].Trim()
                    if ($hpath.StartsWith($src, 'OrdinalIgnoreCase') -and $procId -ne $PID -and $pids -notcontains $procId) {
                        $pids += $procId
                    }
                }
            }
            return $pids
        } catch {}
    }
    foreach ($n in $script:FallbackProcs) {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Id -ne $PID -and $pids -notcontains $_.Id) { $pids += $_.Id }
        }
    }
    return $pids
}

function Try-RemoveDir($p) {
    Get-ChildItem -LiteralPath $p -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
        try { [System.IO.File]::Delete($_.FullName) } catch {}
    }
    Get-ChildItem -LiteralPath $p -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
        try { [System.IO.Directory]::Delete($_.FullName, $true) } catch {}
    }
    try { [System.IO.Directory]::Delete($p, $true); return $true } catch { return $false }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------- 界面 ----------
$form                 = New-Object System.Windows.Forms.Form
$form.Text            = ('{0}  v{1}' -f $script:AppTitle, $script:AppVersion)
$form.Size            = New-Object System.Drawing.Size(780, 700)
$form.StartPosition   = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox     = $false
$form.Font            = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$form.BackColor       = [System.Drawing.Color]::FromArgb(248, 249, 251)

$lblTitle           = New-Object System.Windows.Forms.Label
$lblTitle.Text      = '着色器缓存搬家工具'
$lblTitle.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 15, [System.Drawing.FontStyle]::Bold)
$lblTitle.Location  = New-Object System.Drawing.Point(20, 14)
$lblTitle.Size      = New-Object System.Drawing.Size(430, 32)
$lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(30, 40, 60)

$lblSub           = New-Object System.Windows.Forms.Label
$lblSub.Text      = '把 NVIDIA 着色器缓存移到其他磁盘，C 盘不再被几十 GB 缓存撑爆'
$lblSub.Location  = New-Object System.Drawing.Point(22, 46)
$lblSub.Size      = New-Object System.Drawing.Size(720, 20)
$lblSub.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 135)

$grpStatus           = New-Object System.Windows.Forms.GroupBox
$grpStatus.Text      = ' 当前状态 '
$grpStatus.Location  = New-Object System.Drawing.Point(20, 74)
$grpStatus.Size      = New-Object System.Drawing.Size(724, 150)
$grpStatus.ForeColor = [System.Drawing.Color]::FromArgb(60, 70, 85)

$script:RowName  = @()
$script:RowState = @()
$script:RowSize  = @()
for ($i = 0; $i -lt 3; $i++) {
    $y = 26 + $i * 30

    $lblName           = New-Object System.Windows.Forms.Label
    $lblName.Location  = New-Object System.Drawing.Point(16, $y)
    $lblName.Size      = New-Object System.Drawing.Size(200, 22)
    $lblName.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)

    $lblState          = New-Object System.Windows.Forms.Label
    $lblState.Location = New-Object System.Drawing.Point(215, $y)
    $lblState.Size     = New-Object System.Drawing.Size(320, 22)

    $lblSize           = New-Object System.Windows.Forms.Label
    $lblSize.Location  = New-Object System.Drawing.Point(540, $y)
    $lblSize.Size      = New-Object System.Drawing.Size(165, 22)
    $lblSize.TextAlign = 'MiddleRight'

    $grpStatus.Controls.AddRange(@($lblName, $lblState, $lblSize))
    $script:RowName  += $lblName
    $script:RowState += $lblState
    $script:RowSize  += $lblSize
}

$lblTotal           = New-Object System.Windows.Forms.Label
$lblTotal.Location  = New-Object System.Drawing.Point(16, 118)
$lblTotal.Size      = New-Object System.Drawing.Size(690, 22)
$lblTotal.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$grpStatus.Controls.Add($lblTotal)

$grpTarget           = New-Object System.Windows.Forms.GroupBox
$grpTarget.Text      = ' 迁移到 '
$grpTarget.Location  = New-Object System.Drawing.Point(20, 234)
$grpTarget.Size      = New-Object System.Drawing.Size(724, 92)
$grpTarget.ForeColor = [System.Drawing.Color]::FromArgb(60, 70, 85)

$lblTgt           = New-Object System.Windows.Forms.Label
$lblTgt.Text      = '目标文件夹：'
$lblTgt.Location  = New-Object System.Drawing.Point(16, 28)
$lblTgt.Size      = New-Object System.Drawing.Size(90, 22)

$cmbTarget               = New-Object System.Windows.Forms.ComboBox
$cmbTarget.Location      = New-Object System.Drawing.Point(105, 25)
$cmbTarget.Size          = New-Object System.Drawing.Size(490, 26)
$cmbTarget.DropDownStyle = 'DropDown'

$btnBrowse           = New-Object System.Windows.Forms.Button
$btnBrowse.Text      = '浏览...'
$btnBrowse.Location  = New-Object System.Drawing.Point(605, 24)
$btnBrowse.Size      = New-Object System.Drawing.Size(100, 28)

$lblTgtHint           = New-Object System.Windows.Forms.Label
$lblTgtHint.Text      = '建议选择空间充足的磁盘（如 E:\NVIDIA_Cache）。工具会在其中自动创建 3 个子文件夹。'
$lblTgtHint.Location  = New-Object System.Drawing.Point(105, 58)
$lblTgtHint.Size      = New-Object System.Drawing.Size(600, 20)
$lblTgtHint.ForeColor = [System.Drawing.Color]::FromArgb(130, 138, 150)

$grpTarget.Controls.AddRange(@($lblTgt, $cmbTarget, $btnBrowse, $lblTgtHint))

$btnMigrate           = New-Object System.Windows.Forms.Button
$btnMigrate.Text      = '迁移到目标位置'
$btnMigrate.Location  = New-Object System.Drawing.Point(20, 338)
$btnMigrate.Size      = New-Object System.Drawing.Size(180, 40)
$btnMigrate.BackColor = [System.Drawing.Color]::FromArgb(47, 111, 235)
$btnMigrate.ForeColor = [System.Drawing.Color]::White
$btnMigrate.FlatStyle = 'Flat'
$btnMigrate.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)

$btnRestore           = New-Object System.Windows.Forms.Button
$btnRestore.Text      = '恢复默认（迁回 C 盘）'
$btnRestore.Location  = New-Object System.Drawing.Point(212, 338)
$btnRestore.Size      = New-Object System.Drawing.Size(200, 40)
$btnRestore.FlatStyle = 'Flat'
$btnRestore.BackColor = [System.Drawing.Color]::FromArgb(240, 242, 245)

$btnRefresh           = New-Object System.Windows.Forms.Button
$btnRefresh.Text      = '刷新状态'
$btnRefresh.Location  = New-Object System.Drawing.Point(424, 338)
$btnRefresh.Size      = New-Object System.Drawing.Size(110, 40)
$btnRefresh.FlatStyle = 'Flat'
$btnRefresh.BackColor = [System.Drawing.Color]::FromArgb(240, 242, 245)

$btnOpen              = New-Object System.Windows.Forms.Button
$btnOpen.Text         = '打开目标文件夹'
$btnOpen.Location     = New-Object System.Drawing.Point(546, 338)
$btnOpen.Size         = New-Object System.Drawing.Size(198, 40)
$btnOpen.FlatStyle    = 'Flat'
$btnOpen.BackColor    = [System.Drawing.Color]::FromArgb(240, 242, 245)

$grpLog           = New-Object System.Windows.Forms.GroupBox
$grpLog.Text      = ' 运行日志 '
$grpLog.Location  = New-Object System.Drawing.Point(20, 390)
$grpLog.Size      = New-Object System.Drawing.Size(724, 250)
$grpLog.ForeColor = [System.Drawing.Color]::FromArgb(60, 70, 85)

$txtLog            = New-Object System.Windows.Forms.TextBox
$txtLog.Location   = New-Object System.Drawing.Point(12, 24)
$txtLog.Size       = New-Object System.Drawing.Size(700, 214)
$txtLog.Multiline  = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.ReadOnly   = $true
$txtLog.BackColor  = [System.Drawing.Color]::FromArgb(252, 252, 253)
$txtLog.Font       = New-Object System.Drawing.Font('Consolas', 9)
$grpLog.Controls.Add($txtLog)

$form.Controls.AddRange(@($lblTitle, $lblSub, $grpStatus, $grpTarget, $btnMigrate, $btnRestore, $btnRefresh, $btnOpen, $grpLog))

# ---------- 界面逻辑 ----------
function Write-Log($msg) {
    $txtLog.AppendText(('[{0}] {1}' -f (Get-Date).ToString('HH:mm:ss'), $msg) + "`r`n")
    $txtLog.SelectionStart = $txtLog.Text.Length
    $txtLog.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-Status {
    $defs  = Get-CacheDefs
    $total = 0
    for ($i = 0; $i -lt $defs.Count; $i++) {
        $d  = $defs[$i]
        $it = Get-Item -LiteralPath $d.Src -Force -ErrorAction SilentlyContinue
        $script:RowName[$i].Text = $d.Label
        if ($it -and $it.LinkType -eq 'Junction') {
            $script:RowState[$i].Text = '已迁移 → ' + ($it.Target -join ',')
            $script:RowState[$i].ForeColor = [System.Drawing.Color]::FromArgb(30, 140, 90)
            $sz = 0
            try { $sz = (Get-ChildItem -LiteralPath $d.Src -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch {}
            if ($null -eq $sz) { $sz = 0 }
            $script:RowSize[$i].Text = ('({0})' -f (Format-Size $sz))
            $script:RowSize[$i].ForeColor = [System.Drawing.Color]::FromArgb(120, 130, 145)
        } else {
            $sz = Get-LocalSize $d.Src
            $total += $sz
            $script:RowState[$i].Text = '位于 C 盘'
            $script:RowState[$i].ForeColor = [System.Drawing.Color]::FromArgb(90, 95, 105)
            $script:RowSize[$i].Text = Format-Size $sz
            $script:RowSize[$i].ForeColor = [System.Drawing.Color]::FromArgb(60, 65, 75)
        }
    }
    if ($total -eq 0) {
        $lblTotal.Text = '当前 C 盘已无着色器缓存占用 ✔'
        $lblTotal.ForeColor = [System.Drawing.Color]::FromArgb(30, 140, 90)
    } else {
        $lblTotal.Text = ('当前 C 盘被着色器缓存占用：{0}' -f (Format-Size $total))
        $lblTotal.ForeColor = [System.Drawing.Color]::FromArgb(200, 70, 50)
    }
}

function Set-Busy([bool]$b) {
    $script:Busy = $b
    $btnMigrate.Enabled = -not $b
    $btnRestore.Enabled = -not $b
    $btnRefresh.Enabled = -not $b
    $btnBrowse.Enabled  = -not $b
    $cmbTarget.Enabled  = -not $b
    if ($b) { $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor }
    else    { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
}

function Initialize-Targets {
    $drives = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' |
              Where-Object { $_.DeviceID -ne 'C:' -and $_.FreeSpace -gt 20GB } |
              Sort-Object FreeSpace -Descending
    $cmbTarget.Items.Clear()
    foreach ($dv in $drives) {
        $free = [math]::Round($dv.FreeSpace / 1GB, 0)
        $cmbTarget.Items.Add(('{0}\NVIDIA_Cache   （可用 {1} GB）' -f $dv.DeviceID, $free)) | Out-Null
    }
    if ($cmbTarget.Items.Count -gt 0) {
        $cmbTarget.SelectedIndex = 0
        $cmbTarget.Text = $cmbTarget.Items[0].ToString()
    }
}

function Get-TargetPath {
    $raw = $cmbTarget.Text
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    $raw = ($raw -split '（')[0].Trim()
    $raw = $raw.TrimEnd('\')
    if ($raw -match '^[A-Za-z]:$') { $raw = $raw + '\' }
    return $raw
}

# ---------- 按钮事件 ----------
$btnRefresh.Add_Click({
    Update-Status
    Write-Log '状态已刷新'
})

$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择存放着色器缓存的文件夹'
    $cur = Get-TargetPath
    if ($cur -and (Test-Path $cur)) { $dlg.SelectedPath = $cur }
    if ($dlg.ShowDialog() -eq 'OK') { $cmbTarget.Text = $dlg.SelectedPath.TrimEnd('\') }
})

$btnOpen.Add_Click({
    $t = Get-TargetPath
    if ($t -and (Test-Path $t)) { Start-Process explorer.exe $t }
    else { [System.Windows.Forms.MessageBox]::Show('目标文件夹还不存在。', '提示') | Out-Null }
})

$btnMigrate.Add_Click({
    if ($script:Busy) { return }
    $target = Get-TargetPath
    if (-not $target) { [System.Windows.Forms.MessageBox]::Show('请先选择目标文件夹。','提示') | Out-Null; return }
    if ($target -like 'C:*') { [System.Windows.Forms.MessageBox]::Show('目标不能是 C 盘，否则没有意义。','提示') | Out-Null; return }
    $drive = $target.Substring(0,2)
    if (-not (Test-Path $drive)) { [System.Windows.Forms.MessageBox]::Show('目标磁盘不存在。','提示') | Out-Null; return }

    $msg = @"
即将把着色器缓存迁移到：
$target

迁移过程中会临时关闭正在占用缓存的程序：
  · Windows 资源管理器（桌面会消失几秒后自动恢复）
  · NVIDIA Overlay、罗技 G HUB
  · 浏览器 / QQ / Steam（如它们持有缓存）

请务必先保存这些程序中的工作内容。

是否继续？
"@
    if ([System.Windows.Forms.MessageBox]::Show($msg, '确认迁移', 'YesNo', 'Warning') -ne 'Yes') { return }

    Set-Busy $true
    $autoShellOrig = 1
    try {
        $autoShellOrig = [int](Get-ItemProperty -Path $script:WLR -Name AutoRestartShell -ErrorAction SilentlyContinue).AutoRestartShell

        Write-Log '=== 开始迁移 ==='
        foreach ($s in $script:SVC) {
            try { Stop-Service -Name $s -Force -ErrorAction Stop; Write-Log "已停止服务 $s" } catch { Write-Log "无法停止 $s（可忽略）" }
        }
        Set-ItemProperty -Path $script:WLR -Name AutoRestartShell -Value 0 -Type DWord -Force
        Write-Log '已临时禁止资源管理器自动重启'
        Start-Sleep -Seconds 2

        foreach ($d in Get-CacheDefs) {
            $src = $d.Src
            $dst = Join-Path $target $d.Sub

            if (-not (Test-Path -LiteralPath $src)) { Write-Log "$($d.Label)：目录不存在，跳过"; continue }
            $it = Get-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
            if ($it -and $it.LinkType -eq 'Junction') { Write-Log "$($d.Label)：已经是链接，跳过"; continue }

            if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
            Write-Log "$($d.Label)：正在备份数据到 $dst ..."
            robocopy $src $dst /E /R:0 /W:0 /NFL /NDL /NJH /NJS /MT:8 | Out-Null
            Write-Log "$($d.Label)：备份完成，开始释放文件占用 ..."

            $done = $false
            for ($r = 1; $r -le 12; $r++) {
                $pids = Get-Holders $src
                if ($pids.Count -gt 0) {
                    Write-Log "  第 $r 轮：结束占用进程 $($pids -join ', ')"
                    foreach ($procId in $pids) { try { Stop-Process -Id $procId -Force -ErrorAction Stop } catch {} }
                    Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Milliseconds 900
                }
                if (Try-RemoveDir $src) { $done = $true; Write-Log "  第 $r 轮：目录已清空"; break }
                Start-Sleep -Milliseconds 700
            }

            if ($done) {
                New-Item -ItemType Junction -Path $src -Target $dst -Force | Out-Null
                $chk = Get-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                if ($chk.LinkType -eq 'Junction') { Write-Log "$($d.Label)：✔ 迁移成功 -> $dst" }
                else { Write-Log "$($d.Label)：✘ 链接创建失败" }
            } else {
                Write-Log "$($d.Label)：✘ 仍有进程占用，未能迁移（数据未丢失）"
                if (-not (Test-Path $src)) { New-Item -ItemType Directory -Path $src -Force | Out-Null }
            }
        }
    } catch {
        Write-Log ('发生错误：' + $_.Exception.Message)
    } finally {
        foreach ($s in $script:SVC) { try { Start-Service -Name $s -ErrorAction Stop } catch {} }
        try { Set-ItemProperty -Path $script:WLR -Name AutoRestartShell -Value $autoShellOrig -Type DWord -Force } catch {}
        if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
        Write-Log '已恢复 NVIDIA 服务、资源管理器设置'
        Write-Log '=== 迁移结束 ==='
        Update-Status
        Set-Busy $false
    }
})

$btnRestore.Add_Click({
    if ($script:Busy) { return }
    $defs = Get-CacheDefs
    $linked = @($defs | Where-Object {
        $x = Get-Item -LiteralPath $_.Src -Force -ErrorAction SilentlyContinue
        $x -and $x.LinkType -eq 'Junction'
    })
    if ($linked.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('当前没有需要恢复的链接，缓存本来就在 C 盘。', '提示') | Out-Null
        return
    }
    $msg = "将把以下缓存恢复为 C 盘本地目录：`r`n`r`n" +
           (($linked | ForEach-Object { '  · ' + $_.Label }) -join "`r`n") +
           "`r`n`r`n注意：原缓存文件会保留在目标盘（不会删除），C 盘目录恢复为空，游戏下次运行时自动重建缓存。`r`n`r`n是否继续？"
    if ([System.Windows.Forms.MessageBox]::Show($msg, '确认恢复', 'YesNo', 'Question') -ne 'Yes') { return }

    Set-Busy $true
    try {
        Write-Log '=== 开始恢复 ==='
        foreach ($d in $defs) {
            $src = $d.Src
            $it = Get-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
            if (-not $it -or $it.LinkType -ne 'Junction') { Write-Log "$($d.Label)：本来就是本地目录，跳过"; continue }
            $oldTarget = ($it.Target -join ',')
            $ok = $false
            try {
                $it.Delete()          # 非递归，只删链接本身
                $ok = -not (Test-Path -LiteralPath $src)
            } catch {
                try { [System.IO.Directory]::Delete($src, $false); $ok = -not (Test-Path -LiteralPath $src) } catch {}
            }
            if ($ok) {
                New-Item -ItemType Directory -Path $src -Force | Out-Null
                Write-Log "$($d.Label)：✔ 已恢复为 C 盘本地目录（原数据仍在 $oldTarget）"
            } else {
                Write-Log "$($d.Label)：✘ 恢复失败，可能正被占用"
            }
        }
        Write-Log '=== 恢复结束 ==='
    } finally {
        Update-Status
        Set-Busy $false
    }
})

# ---------- 启动 ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Log ('{0} v{1}' -f $script:AppName, $script:AppVersion)
Write-Log ('工作目录：' + $script:ToolDir)
if (Test-Path $script:HandleExe) { Write-Log '进程检测：Sysinternals Handle 已就绪' }
else { Write-Log '提示：未找到 tools\handle64.exe，将使用备用进程名单（成功率略低）' }
if ($isAdmin) { Write-Log '权限检查：管理员 ✔' }
else { Write-Log '警告：当前不是管理员权限，迁移会失败。请右键「以管理员身份运行」' }

Initialize-Targets
Update-Status
Write-Log '就绪。选择目标位置后点击「迁移到目标位置」。'

if ($Headless -or $env:SCM_HEADLESS -eq '1') {
    $diag = @(
        'HEADLESS_INIT_OK',
        ('Version='       + $script:AppVersion),
        ('ToolDir='       + $script:ToolDir),
        ('HandleExe='     + $script:HandleExe + ' exists=' + (Test-Path $script:HandleExe)),
        ('Admin='         + $isAdmin),
        ('TargetOptions=' + $cmbTarget.Items.Count),
        ('TotalLabel='    + $lblTotal.Text)
    )
    $diag | Out-File (Join-Path $script:ToolDir 'headless_result.txt') -Encoding UTF8
    $form.Dispose()
    return
}

[void]$form.ShowDialog()
