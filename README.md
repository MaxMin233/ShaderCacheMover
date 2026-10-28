# NVIDIA 着色器缓存搬家工具 · Shader Cache Mover

一个 Windows 小工具：把 NVIDIA 的着色器缓存从 C 盘搬到其他磁盘，**游戏和驱动完全无感知**，并且可以随时一键还原。

> 解决什么问题？现代游戏（尤其是 UE5 / D3D12 大作）会在 `C:\Users\<你>\AppData\Local\NVIDIA\DXCache` 里堆积大量着色器缓存。实测有人的这份缓存 4 天从 19 GB 涨到 34 GB，C 盘直接被吃满。删掉它又会导致游戏重新编译着色器、加载变慢。
>
> 本工具的做法不是删除，而是**搬家 + 建链接（NTFS junction）**：目录内容真实存放在其他磁盘，但原路径依然可用，游戏读写的还是那个路径，实际读写的却是新位置。

## 功能

- 一键把三类缓存迁移到任意磁盘（自动列出可用空间充足的分区）
- 覆盖 D3D 与 OpenGL 两类游戏：
  - `%LOCALAPPDATA%\NVIDIA\DXCache` — DirectX 游戏着色器缓存
  - `%LOCALAPPDATA%\AppData\LocalLow\NVIDIA\DXCache` — LocalLow 缓存
  - `%LOCALAPPDATA%\NVIDIA\GLCache` — OpenGL 游戏着色器缓存
- 图形界面实时显示每项缓存的当前状态、大小、C 盘合计占用
- **一键恢复**：把链接还原成 C 盘本地目录（原数据保留在目标盘，不会误删）
- 迁移前自动备份到目标盘，失败不丢数据
- 自动处理"文件被占用"的难题（详见下方原理）

## 界面

```
┌────────────────────────────────────────────────────┐
│  着色器缓存搬家工具                                  │
│  把 NVIDIA 着色器缓存移到其他磁盘，C 盘不再被撑爆       │
├────────────────────────────────────────────────────┤
│  当前状态                                           │
│   DXCache (DirectX 游戏)  位于 C 盘          34.5 GB │
│   DXCache (LocalLow)      已迁移 → E:\...     54 MB │
│   GLCache (OpenGL 游戏)   位于 C 盘             0 MB │
│  当前 C 盘被着色器缓存占用：34.5 GB                   │
├────────────────────────────────────────────────────┤
│  迁移到： [E:\NVIDIA_Cache  （可用 428 GB） ▼] [浏览]│
├────────────────────────────────────────────────────┤
│  [迁移到目标位置] [恢复默认] [刷新状态] [打开文件夹]      │
├────────────────────────────────────────────────────┤
│  运行日志                                           │
└────────────────────────────────────────────────────┘
```

## 系统要求

| 项目 | 要求 |
|---|---|
| 操作系统 | Windows 10 / 11（64 位） |
| 权限 | 管理员（程序会自行请求 UAC 提权） |
| 依赖 | 无。EXE 版本自带 Sysinternals Handle（进程占用检测） |
| 目标磁盘 | 建议剩余空间 ≥ 当前缓存大小的 1.5 倍 |

## 使用方法

### 方式一：直接运行 EXE（推荐）

1. 下载 `ShaderCacheMover.exe`
2. 双击运行，在 UAC 提示中点「是」
3. 界面上会列出三个缓存目录的当前状态
4. 在「迁移到」下拉框选择一个非 C 盘的位置（如 `E:\NVIDIA_Cache`），或点「浏览」自选
5. 点「迁移到目标位置」，确认风险提示后等待完成
6. 看到日志出现 `✔ 迁移成功` 即可

> 迁移过程中会临时关闭正在占用缓存文件的程序（资源管理器、浏览器、QQ、Steam、NVIDIA Overlay 等），**请先保存工作**。桌面会消失几秒后自动恢复，这是正常现象。

### 方式二：从源码运行

```powershell
# 以管理员身份打开 PowerShell
powershell -ExecutionPolicy Bypass -STA -File .\src\ShaderCacheMover.ps1
```

### 恢复默认（迁回 C 盘）

点「恢复默认（迁回 C 盘）」→ 确认。链接会被移除，C 盘目录恢复为空目录，游戏下次运行自动重建缓存。**目标盘上的旧缓存文件不会被删除**，需要的话可以自己清理。

## 工作原理

### 为什么删不掉这些缓存文件？

迁移的难点不在复制，而在于 `DXCache` 目录**永远处于被占用状态**：

- `explorer.exe`（桌面本身）会持有其中几个缓存文件的句柄
- `NVIDIA Overlay.exe` 由 NVIDIA 服务守护，杀掉后 2 秒内自动重生，重生后又把文件抢回去
- `explorer.exe` 被结束后，Windows 的 shell 自愈机制（`AutoRestartShell=1`）会立刻把它拉起来

只要**任何一个**文件还被打开，目录就无法删除，junction 也就建不起来。

### 本工具的解决顺序

```
1. 停掉 NVIDIA 三个服务（NVDisplay.ContainerLocalSystem / NvContainerLocalSystem / FvSvc）
   → 断掉 NVIDIA Overlay 的重生源头
2. 临时把 AutoRestartShell 设为 0
   → 断掉 explorer 的自愈
3. 循环 12 轮：查占用者 → 结束它们 → 立刻尝试删除
   → 删除必须紧跟杀进程执行，隔一个轮次就会被重生进程抢回去
4. 目录删掉后立刻创建 junction 指回目标盘
5. finally：无条件恢复服务、注册表、资源管理器
```

### 为什么不用安全模式？

试过，**没用**。安全模式下 `explorer.exe` 依然运行，依然锁着文件。而且 `bcdedit` 修改启动项一旦清理失败，用户会被困在安全模式里出不来——风险远大于收益。

### 为什么恢复时要"非递归删除"？

junction 本质是一个重解析点。用递归删除（`recursive=true`）有删掉目标盘真实内容的风险。本工具用 `DirectoryInfo.Delete()`（非递归），只删除链接本身。

## 从源码构建

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

构建脚本使用 **Windows 自带的 IExpress**，把 `ShaderCacheMover.ps1` + `launcher.bat` + `handle64.exe` 打包成单文件自解压 EXE，输出到 `dist\ShaderCacheMover.exe`。

> 为什么不用 PS2EXE？在部分执行策略为 `Restricted` 的机器上，PS2EXE 产物会在启动时崩溃（`0xC0000005` 访问冲突）。IExpress 不依赖 PowerShell 宿主初始化，兼容性更好。

## 项目结构

```
ShaderCacheMover/
├── src/
│   └── ShaderCacheMover.ps1    # 主程序（PowerShell + WinForms）
├── tools/
│   └── handle64.exe            # Sysinternals Handle（进程句柄检测）
├── dist/
│   └── ShaderCacheMover.exe    # 构建产物（单文件，可直接分发）
├── build.ps1                   # 构建脚本（IExpress 打包）
├── README.md
├── CHANGELOG.md
└── LICENSE
```

## 常见问题

**Q：迁移后游戏会变慢吗？**
不会。缓存文件内容完整保留，游戏读到的还是原来的路径（junction 透明转发），不需要重新编译着色器。

**Q：目标盘满了会怎样？**
NVIDIA 驱动会自动淘汰旧缓存条目，不会无限增长。但如果目标盘空间吃紧，建议换一个更大的分区，或执行「恢复默认」后清理。

**Q：杀毒软件报警？**
自解压 + 脚本执行的 EXE 容易被启发式引擎误判。本程序不含任何网络请求、不写入系统关键区域，源码完全公开可审计。如果出现拦截，可将文件加入信任列表，或改用「方式二」直接运行源码。

**Q：能迁移其他软件的缓存吗？**
可以。把 `src\ShaderCacheMover.ps1` 里 `Get-CacheDefs` 函数的路径改掉即可，迁移引擎是通用的。

**Q：迁移失败提示"仍有进程占用"？**
有可能某个非常驻进程（如正在运行的安装程序）恰好打开了缓存文件。关闭相关程序后点「刷新状态」重试即可，数据不会丢失。

## 免责声明

本工具通过 NTFS junction 改变目录存储位置。虽然已在 Windows 10/11 上验证有效，并内置了备份与恢复机制，但仍建议：

- 迁移前自行确认目标盘有足够空间
- 重要数据不要依赖本工具保管
- 使用风险自负

## 许可证

[MIT License](LICENSE)

## 致谢

- [Sysinternals Handle](https://learn.microsoft.com/sysinternals/downloads/handle) — 进程句柄检测
