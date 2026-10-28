# 更新日志

本项目遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [1.0.0] - 2026-10-27

首个版本。

### 新增
- 图形界面（PowerShell + WinForms），实时显示三项缓存的迁移状态与占用大小
- 支持迁移 NVIDIA 三类着色器缓存：`DXCache`、`LocalLow DXCache`、`GLCache`
- 目标位置自动列出可用空间 > 20 GB 的非 C 盘分区，也支持手动浏览选择
- 一键恢复：把 junction 还原为 C 盘本地目录，目标盘数据保留
- 迁移前自动 robocopy 备份，失败不丢数据
- 完整的运行日志，每个阶段（停服务 / 备份 / 释放占用 / 建链接）都有输出

### 技术要点
- 攻克"缓存目录永远被占用"的难题：停止 NVIDIA 三个服务断开 `NVIDIA Overlay` 重生、
  临时关闭 `AutoRestartShell` 断开 `explorer` 自愈、并在同一轮循环内完成"杀进程 → 立即删除"
- 使用 Sysinternals Handle 动态识别文件占用者，避免硬编码进程名单
- 恢复时使用非递归删除，只删除 junction 链接本身，不会误删目标盘数据
- 构建采用 Windows 自带 IExpress 打包成单文件 EXE，规避 PS2EXE 在
  `ExecutionPolicy=Restricted` 机器上的 `0xC0000005` 崩溃问题
