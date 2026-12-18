# C# 原生版（WinForms）

原版主程序为 PowerShell 脚本，经 IExpress 打包成自解压 EXE 运行，启动时会闪现两次 PowerShell 控制台窗口。本目录提供一份用 C# WinForms 重写的原生版本，界面与业务逻辑与原版保持一致，产物为单个原生 exe。

## 与原版的差异

- 无控制台窗口：编译目标 `winexe`，清单声明 `requireAdministrator`，双击直接弹 UAC 提权，不再有 PowerShell 闪窗。
- 服务状态记录（1.0.1）：停止服务前先记录三个 NVIDIA 服务的原始状态，迁移结束后仅恢复原本处于运行状态的服务；原本停止的保持停止，原本不存在的直接跳过。原版为无条件拉起。
- 其余界面布局、颜色、字体、迁移流程、恢复流程、备用进程名单均与原版一致。

## 构建

需要 Windows 10 / 11 自带的 .NET Framework 4.8.1 编译器（`v4.0.30319\csc.exe`），无需额外安装。

双击 `build.bat`，或在命令行执行：

```
csharp\build.bat
```

脚本会从 `..\tools\` 复制 `handle64.exe` 到本目录，编译生成 `csharp\ShaderCacheMover.exe`。成功时显示 `BUILD OK`。

## 使用

双击 `csharp\ShaderCacheMover.exe`，在 UAC 提示中确认，其余操作与主 README 相同：选择目标位置后点击「迁移到目标位置」，或点击「恢复默认（迁回 C 盘）」。

## 目录结构

```
csharp/
├── ShaderCacheMover.cs   # 主程序（C# WinForms，单文件）
├── app.manifest          # 清单，声明 requireAdministrator
├── build.bat             # 构建脚本（调用系统 csc.exe）
├── .gitignore            # 忽略编译产物与复制的 handle64.exe
└── README.md
```

## 许可证

MIT，与主项目一致。基于 [MaxMin233/ShaderCacheMover](https://github.com/MaxMin233/ShaderCacheMover) 的 PowerShell 版改写，原作者版权声明见根目录 LICENSE。
