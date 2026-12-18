using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace ShaderCacheMover
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }

    internal sealed class CacheDef
    {
        public string Key;
        public string Label;
        public string Src;
        public string Sub;
    }

    internal sealed class MainForm : Form
    {
        private const string AppName = "ShaderCacheMover";
        private const string AppTitle = "NVIDIA 着色器缓存搬家工具";
        private const string AppVersion = "1.0.1";
        private const string WinlogonKey = @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon";

        private static readonly string[] ServiceNames = new string[]
        {
            "NVDisplay.ContainerLocalSystem", "NvContainerLocalSystem", "FvSvc"
        };

        // 缺少 Sysinternals Handle 时退化为按已知进程名匹配
        private static readonly string[] FallbackProcs = new string[]
        {
            "explorer", "NVIDIA Overlay", "nvsphelper64", "lghub_system_tray", "lghub_agent",
            "SystemSettings", "msedge", "chrome", "QQ", "steamwebhelper", "steam",
            "asus_framework", "wetype_renderer", "wetype_update", "WorkBuddy"
        };

        private bool busy;
        private readonly string toolDir;
        private readonly string handleExe;

        private Label lblTitle;
        private Label lblSub;
        private Label lblTotal;
        private GroupBox grpStatus;
        private GroupBox grpTarget;
        private GroupBox grpLog;
        private Label[] rowName = new Label[3];
        private Label[] rowState = new Label[3];
        private Label[] rowSize = new Label[3];
        private ComboBox cmbTarget;
        private Button btnBrowse;
        private Button btnMigrate;
        private Button btnRestore;
        private Button btnRefresh;
        private Button btnOpen;
        private TextBox txtLog;

        public MainForm()
        {
            BuildUi();
            toolDir = Application.StartupPath;
            handleExe = ResolveHandleExe(toolDir);

            WriteLog(string.Format("{0} v{1}", AppName, AppVersion));
            WriteLog("工作目录：" + toolDir);
            if (File.Exists(handleExe)) WriteLog("进程检测：Sysinternals Handle 已就绪");
            else WriteLog("提示：未找到 tools\\handle64.exe，将使用备用进程名单（成功率略低）");
            if (IsAdmin()) WriteLog("权限检查：管理员 ✔");
            else WriteLog("警告：当前不是管理员权限，迁移会失败。请右键「以管理员身份运行」");

            InitializeTargets();
            UpdateStatus();
            WriteLog("就绪。选择目标位置后点击「迁移到目标位置」。");
        }

        // ---------- 界面 ----------
        private void BuildUi()
        {
            this.Text = string.Format("{0}  v{1}", AppTitle, AppVersion);
            this.Size = new Size(780, 700); // [尺寸] 窗口大小
            this.StartPosition = FormStartPosition.CenterScreen;
            this.FormBorderStyle = FormBorderStyle.FixedDialog;
            this.MaximizeBox = false;
            this.Font = new Font("Microsoft YaHei UI", 9F); // [字体] 全局字体
            this.BackColor = Color.FromArgb(248, 249, 251); // [颜色] 窗口背景

            lblTitle = new Label();
            lblTitle.Text = "着色器缓存搬家工具";
            lblTitle.Font = new Font("Microsoft YaHei UI", 15F, FontStyle.Bold); // [字体] 标题字体
            lblTitle.Location = new Point(20, 14);
            lblTitle.Size = new Size(430, 32);
            lblTitle.ForeColor = Color.FromArgb(30, 40, 60); // [颜色] 标题前景

            lblSub = new Label();
            lblSub.Text = "把 NVIDIA 着色器缓存移到其他磁盘，C 盘不再被几十 GB 缓存撑爆";
            lblSub.Location = new Point(22, 46);
            lblSub.Size = new Size(720, 20);
            lblSub.ForeColor = Color.FromArgb(110, 120, 135); // [颜色] 副标题前景

            grpStatus = new GroupBox();
            grpStatus.Text = " 当前状态 ";
            grpStatus.Location = new Point(20, 74);
            grpStatus.Size = new Size(724, 150);
            grpStatus.ForeColor = Color.FromArgb(60, 70, 85); // [颜色] 分组标题前景

            for (int i = 0; i < 3; i++)
            {
                int y = 26 + i * 30; // [尺寸] 状态行间距

                rowName[i] = new Label();
                rowName[i].Location = new Point(16, y);
                rowName[i].Size = new Size(200, 22);
                rowName[i].Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Bold); // [字体] 缓存名称字体

                rowState[i] = new Label();
                rowState[i].Location = new Point(215, y);
                rowState[i].Size = new Size(320, 22);

                rowSize[i] = new Label();
                rowSize[i].Location = new Point(540, y);
                rowSize[i].Size = new Size(165, 22);
                rowSize[i].TextAlign = ContentAlignment.MiddleRight;

                grpStatus.Controls.Add(rowName[i]);
                grpStatus.Controls.Add(rowState[i]);
                grpStatus.Controls.Add(rowSize[i]);
            }

            lblTotal = new Label();
            lblTotal.Location = new Point(16, 118);
            lblTotal.Size = new Size(690, 22);
            lblTotal.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Bold); // [字体] 合计字体
            grpStatus.Controls.Add(lblTotal);

            grpTarget = new GroupBox();
            grpTarget.Text = " 迁移到 ";
            grpTarget.Location = new Point(20, 234);
            grpTarget.Size = new Size(724, 92);
            grpTarget.ForeColor = Color.FromArgb(60, 70, 85); // [颜色] 分组标题前景

            Label lblTgt = new Label();
            lblTgt.Text = "目标文件夹：";
            lblTgt.Location = new Point(16, 28);
            lblTgt.Size = new Size(90, 22);

            cmbTarget = new ComboBox();
            cmbTarget.Location = new Point(105, 25);
            cmbTarget.Size = new Size(490, 26);
            cmbTarget.DropDownStyle = ComboBoxStyle.DropDown;

            btnBrowse = new Button();
            btnBrowse.Text = "浏览...";
            btnBrowse.Location = new Point(605, 24);
            btnBrowse.Size = new Size(100, 28);
            btnBrowse.Click += OnBrowse;

            Label lblTgtHint = new Label();
            lblTgtHint.Text = "建议选择空间充足的磁盘（如 E:\\NVIDIA_Cache）。工具会在其中自动创建 3 个子文件夹。";
            lblTgtHint.Location = new Point(105, 58);
            lblTgtHint.Size = new Size(600, 20);
            lblTgtHint.ForeColor = Color.FromArgb(130, 138, 150); // [颜色] 提示文字前景

            grpTarget.Controls.Add(lblTgt);
            grpTarget.Controls.Add(cmbTarget);
            grpTarget.Controls.Add(btnBrowse);
            grpTarget.Controls.Add(lblTgtHint);

            btnMigrate = new Button();
            btnMigrate.Text = "迁移到目标位置";
            btnMigrate.Location = new Point(20, 338);
            btnMigrate.Size = new Size(180, 40);
            btnMigrate.BackColor = Color.FromArgb(47, 111, 235); // [颜色] 主按钮背景
            btnMigrate.ForeColor = Color.White; // [颜色] 主按钮前景
            btnMigrate.FlatStyle = FlatStyle.Flat;
            btnMigrate.Font = new Font("Microsoft YaHei UI", 10F, FontStyle.Bold); // [字体] 主按钮字体
            btnMigrate.Click += OnMigrate;

            btnRestore = new Button();
            btnRestore.Text = "恢复默认（迁回 C 盘）";
            btnRestore.Location = new Point(212, 338);
            btnRestore.Size = new Size(200, 40);
            btnRestore.FlatStyle = FlatStyle.Flat;
            btnRestore.BackColor = Color.FromArgb(240, 242, 245); // [颜色] 次按钮背景
            btnRestore.Click += OnRestore;

            btnRefresh = new Button();
            btnRefresh.Text = "刷新状态";
            btnRefresh.Location = new Point(424, 338);
            btnRefresh.Size = new Size(110, 40);
            btnRefresh.FlatStyle = FlatStyle.Flat;
            btnRefresh.BackColor = Color.FromArgb(240, 242, 245); // [颜色] 次按钮背景
            btnRefresh.Click += OnRefresh;

            btnOpen = new Button();
            btnOpen.Text = "打开目标文件夹";
            btnOpen.Location = new Point(546, 338);
            btnOpen.Size = new Size(198, 40);
            btnOpen.FlatStyle = FlatStyle.Flat;
            btnOpen.BackColor = Color.FromArgb(240, 242, 245); // [颜色] 次按钮背景
            btnOpen.Click += OnOpen;

            grpLog = new GroupBox();
            grpLog.Text = " 运行日志 ";
            grpLog.Location = new Point(20, 390);
            grpLog.Size = new Size(724, 250);
            grpLog.ForeColor = Color.FromArgb(60, 70, 85); // [颜色] 分组标题前景

            txtLog = new TextBox();
            txtLog.Location = new Point(12, 24);
            txtLog.Size = new Size(700, 214);
            txtLog.Multiline = true;
            txtLog.ScrollBars = ScrollBars.Vertical;
            txtLog.ReadOnly = true;
            txtLog.BackColor = Color.FromArgb(252, 252, 253); // [颜色] 日志框背景
            txtLog.Font = new Font("Consolas", 9F); // [字体] 日志字体
            grpLog.Controls.Add(txtLog);

            this.Controls.AddRange(new Control[]
            {
                lblTitle, lblSub, grpStatus, grpTarget,
                btnMigrate, btnRestore, btnRefresh, btnOpen, grpLog
            });
        }

        // ---------- 通用函数 ----------
        private static string ResolveHandleExe(string dir)
        {
            string[] candidates = new string[]
            {
                Path.Combine(dir, @"tools\handle64.exe"),
                Path.Combine(dir, "handle64.exe")
            };
            foreach (string c in candidates)
            {
                if (File.Exists(c)) return c;
            }
            return candidates[0];
        }

        private static bool IsAdmin()
        {
            try
            {
                var id = System.Security.Principal.WindowsIdentity.GetCurrent();
                var p = new System.Security.Principal.WindowsPrincipal(id);
                return p.IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
            }
            catch { return false; }
        }

        private static string FormatSize(double bytes)
        {
            if (bytes <= 0) return "0 MB";
            if (bytes >= 1073741824.0) return string.Format("{0:N2} GB", bytes / 1073741824.0);
            if (bytes >= 1048576.0) return string.Format("{0:N1} MB", bytes / 1048576.0);
            return string.Format("{0:N0} KB", bytes / 1024.0);
        }

        private static List<CacheDef> GetCacheDefs()
        {
            string localAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            string userProfile = Environment.GetEnvironmentVariable("USERPROFILE");
            return new List<CacheDef>
            {
                new CacheDef { Key = "DXCache",  Label = "DXCache  (DirectX 游戏)", Src = Path.Combine(localAppData, @"NVIDIA\DXCache"),               Sub = "DXCache" },
                new CacheDef { Key = "LocalLow", Label = "DXCache  (LocalLow)",     Src = Path.Combine(userProfile, @"AppData\LocalLow\NVIDIA\DXCache"), Sub = "LocalLow_DXCache" },
                new CacheDef { Key = "GLCache",  Label = "GLCache  (OpenGL 游戏)",  Src = Path.Combine(localAppData, @"NVIDIA\GLCache"),               Sub = "GLCache" }
            };
        }

        private static bool PathExists(string path)
        {
            try { File.GetAttributes(path); return true; }
            catch { return false; }
        }

        private static bool IsJunction(string path)
        {
            try
            {
                FileAttributes a = File.GetAttributes(path);
                return (a & FileAttributes.ReparsePoint) != 0;
            }
            catch { return false; }
        }

        private static void SumDir(string dir, ref double sum)
        {
            try
            {
                foreach (string f in Directory.GetFiles(dir))
                {
                    try { sum += new FileInfo(f).Length; } catch { }
                }
            }
            catch { }
            try
            {
                foreach (string d in Directory.GetDirectories(dir)) SumDir(d, ref sum);
            }
            catch { }
        }

        private static double GetLocalSize(string path)
        {
            if (!PathExists(path)) return 0;
            if (IsJunction(path)) return 0;
            double s = 0;
            SumDir(path, ref s);
            return s;
        }

        private static bool TryRemoveDir(string p)
        {
            try
            {
                foreach (string f in Directory.GetFiles(p))
                {
                    try { File.Delete(f); } catch { }
                }
            }
            catch { }
            try
            {
                foreach (string d in Directory.GetDirectories(p))
                {
                    try { Directory.Delete(d, true); } catch { }
                }
            }
            catch { }
            try { Directory.Delete(p, true); return true; }
            catch { return false; }
        }

        private static bool CreateJunction(string link, string target)
        {
            try
            {
                var psi = new ProcessStartInfo("cmd.exe", "/c mklink /J \"" + link + "\" \"" + target + "\"");
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                using (Process p = Process.Start(psi))
                {
                    p.StandardOutput.ReadToEnd();
                    p.StandardError.ReadToEnd();
                    p.WaitForExit();
                    return p.ExitCode == 0;
                }
            }
            catch { return false; }
        }

        private static void RunRobocopy(string src, string dst)
        {
            try
            {
                var psi = new ProcessStartInfo("robocopy",
                    string.Format("\"{0}\" \"{1}\" /E /R:0 /W:0 /NFL /NDL /NJH /NJS /MT:8", src, dst));
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                using (Process p = Process.Start(psi))
                {
                    p.StandardOutput.ReadToEnd();
                    p.StandardError.ReadToEnd();
                    p.WaitForExit();
                }
            }
            catch { }
        }

        private static bool? IsServiceRunning(string name)
        {
            try
            {
                using (var sc = new ServiceController(name))
                {
                    return sc.Status == ServiceControllerStatus.Running;
                }
            }
            catch { return null; }
        }

        private static void StopServiceSafe(string name)
        {
            using (var sc = new ServiceController(name))
            {
                if (sc.Status != ServiceControllerStatus.Stopped && sc.Status != ServiceControllerStatus.StopPending)
                {
                    sc.Stop();
                    sc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(30));
                }
            }
        }

        private static void StartServiceSafe(string name)
        {
            using (var sc = new ServiceController(name))
            {
                if (sc.Status != ServiceControllerStatus.Running && sc.Status != ServiceControllerStatus.StartPending)
                {
                    sc.Start();
                    sc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(30));
                }
            }
        }

        private static int ReadAutoRestartShell(int def)
        {
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(WinlogonKey, false))
                {
                    if (k != null)
                    {
                        object v = k.GetValue("AutoRestartShell");
                        if (v != null) return Convert.ToInt32(v);
                    }
                }
            }
            catch { }
            return def;
        }

        private static void WriteAutoRestartShell(int val)
        {
            using (RegistryKey k = Registry.LocalMachine.OpenSubKey(WinlogonKey, true))
            {
                if (k != null) k.SetValue("AutoRestartShell", val, RegistryValueKind.DWord);
            }
        }

        // ---------- 读取 junction 目标 ----------
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode,
            IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(IntPtr hDevice, uint dwIoControlCode, IntPtr lpInBuffer,
            int nInBufferSize, IntPtr lpOutBuffer, int nOutBufferSize, out int lpBytesReturned, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr hObject);

        private static string GetLinkTarget(string path)
        {
            IntPtr h = CreateFileW(path, 0x80000000, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero);
            if (h == new IntPtr(-1) || h == IntPtr.Zero) return "";
            try
            {
                IntPtr buf = Marshal.AllocHGlobal(16384);
                try
                {
                    int returned;
                    if (!DeviceIoControl(h, 0x900A8, IntPtr.Zero, 0, buf, 16384, out returned, IntPtr.Zero)) return "";
                    uint tag = (uint)Marshal.ReadInt32(buf, 0);
                    if (tag != 0xA0000003) return "";
                    int subOffset = Marshal.ReadInt16(buf, 8);
                    int subLength = Marshal.ReadInt16(buf, 10);
                    int printOffset = Marshal.ReadInt16(buf, 12);
                    int printLength = Marshal.ReadInt16(buf, 14);
                    string s = "";
                    if (printLength > 0)
                        s = Marshal.PtrToStringUni(new IntPtr(buf.ToInt64() + 16 + printOffset), printLength / 2);
                    else if (subLength > 0)
                        s = Marshal.PtrToStringUni(new IntPtr(buf.ToInt64() + 16 + subOffset), subLength / 2);
                    if (s.StartsWith(@"\??\")) s = s.Substring(4);
                    return s;
                }
                finally { Marshal.FreeHGlobal(buf); }
            }
            finally { CloseHandle(h); }
        }

        // ---------- 界面逻辑 ----------
        private void WriteLog(string msg)
        {
            txtLog.AppendText(string.Format("[{0}] {1}", DateTime.Now.ToString("HH:mm:ss"), msg) + "\r\n");
            txtLog.SelectionStart = txtLog.Text.Length;
            txtLog.ScrollToCaret();
            Application.DoEvents();
        }

        private void UpdateStatus()
        {
            List<CacheDef> defs = GetCacheDefs();
            double total = 0;
            for (int i = 0; i < defs.Count; i++)
            {
                CacheDef d = defs[i];
                rowName[i].Text = d.Label;
                if (PathExists(d.Src) && IsJunction(d.Src))
                {
                    string tgt = GetLinkTarget(d.Src);
                    rowState[i].Text = "已迁移 → " + tgt;
                    rowState[i].ForeColor = Color.FromArgb(30, 140, 90); // [颜色] 已迁移状态文字
                    double sz = 0;
                    SumDir(d.Src, ref sz);
                    rowSize[i].Text = string.Format("({0})", FormatSize(sz));
                    rowSize[i].ForeColor = Color.FromArgb(120, 130, 145); // [颜色] 已迁移大小文字
                }
                else
                {
                    double sz = GetLocalSize(d.Src);
                    total += sz;
                    rowState[i].Text = "位于 C 盘";
                    rowState[i].ForeColor = Color.FromArgb(90, 95, 105); // [颜色] 本地状态文字
                    rowSize[i].Text = FormatSize(sz);
                    rowSize[i].ForeColor = Color.FromArgb(60, 65, 75); // [颜色] 本地大小文字
                }
            }
            if (total == 0)
            {
                lblTotal.Text = "当前 C 盘已无着色器缓存占用 ✔";
                lblTotal.ForeColor = Color.FromArgb(30, 140, 90); // [颜色] 合计正常文字
            }
            else
            {
                lblTotal.Text = string.Format("当前 C 盘被着色器缓存占用：{0}", FormatSize(total));
                lblTotal.ForeColor = Color.FromArgb(200, 70, 50); // [颜色] 合计超限文字
            }
        }

        private void SetBusy(bool b)
        {
            busy = b;
            btnMigrate.Enabled = !b;
            btnRestore.Enabled = !b;
            btnRefresh.Enabled = !b;
            btnBrowse.Enabled = !b;
            cmbTarget.Enabled = !b;
            this.Cursor = b ? Cursors.WaitCursor : Cursors.Default;
        }

        private void InitializeTargets()
        {
            long threshold = 20L * 1024 * 1024 * 1024;
            List<DriveInfo> drives = DriveInfo.GetDrives()
                .Where(dr => dr.DriveType == DriveType.Fixed && dr.IsReady
                    && !string.Equals(dr.Name, "C:\\", StringComparison.OrdinalIgnoreCase)
                    && dr.TotalFreeSpace > threshold)
                .OrderByDescending(dr => dr.TotalFreeSpace)
                .ToList();
            cmbTarget.Items.Clear();
            foreach (DriveInfo dv in drives)
            {
                long free = (long)Math.Round(dv.TotalFreeSpace / (double)(1024L * 1024 * 1024));
                string dev = dv.Name.TrimEnd('\\');
                cmbTarget.Items.Add(string.Format("{0}\\NVIDIA_Cache   （可用 {1} GB）", dev, free));
            }
            if (cmbTarget.Items.Count > 0)
            {
                cmbTarget.SelectedIndex = 0;
                cmbTarget.Text = cmbTarget.Items[0].ToString();
            }
        }

        private string GetTargetPath()
        {
            string raw = cmbTarget.Text;
            if (string.IsNullOrWhiteSpace(raw)) return null;
            int idx = raw.IndexOf('（');
            if (idx >= 0) raw = raw.Substring(0, idx);
            raw = raw.Trim();
            raw = raw.TrimEnd('\\');
            if (Regex.IsMatch(raw, "^[A-Za-z]:$")) raw = raw + "\\";
            return raw;
        }

        private List<int> GetHolders(string src)
        {
            List<int> pids = new List<int>();
            int selfPid = Process.GetCurrentProcess().Id;
            if (File.Exists(handleExe))
            {
                try
                {
                    var psi = new ProcessStartInfo(handleExe, "-accepteula -a -nobanner NVIDIA");
                    psi.CreateNoWindow = true;
                    psi.UseShellExecute = false;
                    psi.RedirectStandardOutput = true;
                    psi.RedirectStandardError = true;
                    StringBuilder sb = new StringBuilder();
                    using (Process p = new Process())
                    {
                        p.StartInfo = psi;
                        p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) sb.AppendLine(e.Data); };
                        p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) sb.AppendLine(e.Data); };
                        p.Start();
                        p.BeginOutputReadLine();
                        p.BeginErrorReadLine();
                        p.WaitForExit();
                    }
                    Regex rx = new Regex(@"pid:\s*(\d+)\s+type:\s*File\s+[0-9A-Fa-f]+:\s+(.+)$");
                    foreach (string line in sb.ToString().Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        Match m = rx.Match(line);
                        if (!m.Success) continue;
                        int procId;
                        if (!int.TryParse(m.Groups[1].Value, out procId)) continue;
                        string hpath = m.Groups[2].Value.Trim();
                        if (hpath.StartsWith(src, StringComparison.OrdinalIgnoreCase)
                            && procId != selfPid && !pids.Contains(procId))
                        {
                            pids.Add(procId);
                        }
                    }
                    return pids;
                }
                catch { }
            }
            foreach (string n in FallbackProcs)
            {
                try
                {
                    foreach (Process pr in Process.GetProcessesByName(n))
                    {
                        if (pr.Id != selfPid && !pids.Contains(pr.Id)) pids.Add(pr.Id);
                    }
                }
                catch { }
            }
            return pids;
        }

        // ---------- 按钮事件 ----------
        private void OnRefresh(object sender, EventArgs e)
        {
            UpdateStatus();
            WriteLog("状态已刷新");
        }

        private void OnBrowse(object sender, EventArgs e)
        {
            using (var dlg = new FolderBrowserDialog())
            {
                dlg.Description = "选择存放着色器缓存的文件夹";
                string cur = GetTargetPath();
                if (!string.IsNullOrEmpty(cur) && Directory.Exists(cur)) dlg.SelectedPath = cur;
                if (dlg.ShowDialog() == DialogResult.OK) cmbTarget.Text = dlg.SelectedPath.TrimEnd('\\');
            }
        }

        private void OnOpen(object sender, EventArgs e)
        {
            string t = GetTargetPath();
            if (!string.IsNullOrEmpty(t) && Directory.Exists(t))
            {
                try { Process.Start("explorer.exe", "\"" + t + "\""); } catch { }
            }
            else
            {
                MessageBox.Show("目标文件夹还不存在。", "提示");
            }
        }

        private void OnMigrate(object sender, EventArgs e)
        {
            if (busy) return;
            string target = GetTargetPath();
            if (string.IsNullOrEmpty(target)) { MessageBox.Show("请先选择目标文件夹。", "提示"); return; }
            if (target.StartsWith("C:", StringComparison.OrdinalIgnoreCase))
            {
                MessageBox.Show("目标不能是 C 盘，否则没有意义。", "提示");
                return;
            }
            string drive = target.Substring(0, 2);
            if (!Directory.Exists(drive + "\\"))
            {
                MessageBox.Show("目标磁盘不存在。", "提示");
                return;
            }

            string msg =
                "即将把着色器缓存迁移到：\r\n" + target + "\r\n\r\n" +
                "迁移过程中会临时关闭正在占用缓存的程序：\r\n" +
                "  · Windows 资源管理器（桌面会消失几秒后自动恢复）\r\n" +
                "  · NVIDIA Overlay、罗技 G HUB\r\n" +
                "  · 浏览器 / QQ / Steam（如它们持有缓存）\r\n\r\n" +
                "请务必先保存这些程序中的工作内容。\r\n\r\n" +
                "是否继续？";
            if (MessageBox.Show(msg, "确认迁移", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;

            SetBusy(true);
            int autoShellOrig = 1;
            Dictionary<string, bool?> svcOrigRunning = new Dictionary<string, bool?>();
            try
            {
                autoShellOrig = ReadAutoRestartShell(1);

                WriteLog("=== 开始迁移 ===");
                foreach (string s in ServiceNames)
                {
                    bool? origRunning = IsServiceRunning(s);
                    svcOrigRunning[s] = origRunning;
                    if (origRunning == null) { WriteLog(string.Format("服务 {0} 不存在，跳过", s)); continue; }
                    if (origRunning == false) { WriteLog(string.Format("服务 {0} 原本未运行，跳过", s)); continue; }
                    try { StopServiceSafe(s); WriteLog("已停止服务 " + s); }
                    catch { WriteLog(string.Format("无法停止 {0}（可忽略）", s)); }
                }
                WriteAutoRestartShell(0);
                WriteLog("已临时禁止资源管理器自动重启");
                Thread.Sleep(2000); // [时间] 停服务后等待毫秒数

                foreach (CacheDef d in GetCacheDefs())
                {
                    string src = d.Src;
                    string dst = Path.Combine(target, d.Sub);

                    if (!PathExists(src)) { WriteLog(d.Label + "：目录不存在，跳过"); continue; }
                    if (IsJunction(src)) { WriteLog(d.Label + "：已经是链接，跳过"); continue; }

                    if (!Directory.Exists(dst)) Directory.CreateDirectory(dst);
                    WriteLog(string.Format("{0}：正在备份数据到 {1} ...", d.Label, dst));
                    RunRobocopy(src, dst);
                    WriteLog(d.Label + "：备份完成，开始释放文件占用 ...");

                    bool done = false;
                    for (int r = 1; r <= 12; r++) // [时间] 释放占用最大轮数
                    {
                        List<int> pids = GetHolders(src);
                        if (pids.Count > 0)
                        {
                            WriteLog(string.Format("  第 {0} 轮：结束占用进程 {1}", r,
                                string.Join(", ", pids.Select(x => x.ToString()).ToArray())));
                            foreach (int procId in pids)
                            {
                                try { Process.GetProcessById(procId).Kill(); } catch { }
                            }
                            foreach (Process ex in Process.GetProcessesByName("explorer"))
                            {
                                try { ex.Kill(); } catch { }
                            }
                            Thread.Sleep(900); // [时间] 杀进程后等待毫秒数
                        }
                        if (TryRemoveDir(src)) { done = true; WriteLog(string.Format("  第 {0} 轮：目录已清空", r)); break; }
                        Thread.Sleep(700); // [时间] 每轮重试间隔毫秒数
                    }

                    if (done)
                    {
                        CreateJunction(src, dst);
                        if (IsJunction(src)) WriteLog(string.Format("{0}：✔ 迁移成功 -> {1}", d.Label, dst));
                        else WriteLog(d.Label + "：✘ 链接创建失败");
                    }
                    else
                    {
                        WriteLog(d.Label + "：✘ 仍有进程占用，未能迁移（数据未丢失）");
                        if (!PathExists(src)) Directory.CreateDirectory(src);
                    }
                }
            }
            catch (Exception ex)
            {
                WriteLog("发生错误：" + ex.Message);
            }
            finally
            {
                foreach (string s in ServiceNames)
                {
                    bool? origRunning;
                    if (!svcOrigRunning.TryGetValue(s, out origRunning) || origRunning != true) continue;
                    try { StartServiceSafe(s); } catch { }
                }
                try { WriteAutoRestartShell(autoShellOrig); } catch { }
                if (Process.GetProcessesByName("explorer").Length == 0)
                {
                    try { Process.Start("explorer.exe"); } catch { }
                }
                WriteLog("已按原状态恢复 NVIDIA 服务，并恢复资源管理器设置");
                WriteLog("=== 迁移结束 ===");
                UpdateStatus();
                SetBusy(false);
            }
        }

        private void OnRestore(object sender, EventArgs e)
        {
            if (busy) return;
            List<CacheDef> defs = GetCacheDefs();
            List<CacheDef> linked = defs.Where(d => PathExists(d.Src) && IsJunction(d.Src)).ToList();
            if (linked.Count == 0)
            {
                MessageBox.Show("当前没有需要恢复的链接，缓存本来就在 C 盘。", "提示");
                return;
            }
            string msg = "将把以下缓存恢复为 C 盘本地目录：\r\n\r\n" +
                string.Join("\r\n", linked.Select(d => "  · " + d.Label).ToArray()) +
                "\r\n\r\n注意：原缓存文件会保留在目标盘（不会删除），C 盘目录恢复为空，游戏下次运行时自动重建缓存。\r\n\r\n是否继续？";
            if (MessageBox.Show(msg, "确认恢复", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;

            SetBusy(true);
            try
            {
                WriteLog("=== 开始恢复 ===");
                foreach (CacheDef d in defs)
                {
                    string src = d.Src;
                    if (!PathExists(src) || !IsJunction(src))
                    {
                        WriteLog(d.Label + "：本来就是本地目录，跳过");
                        continue;
                    }
                    string oldTarget = GetLinkTarget(src);
                    bool ok = false;
                    try
                    {
                        new DirectoryInfo(src).Delete(); // 非递归，只删链接本身
                        ok = !PathExists(src);
                    }
                    catch
                    {
                        try { Directory.Delete(src, false); ok = !PathExists(src); } catch { }
                    }
                    if (ok)
                    {
                        Directory.CreateDirectory(src);
                        WriteLog(string.Format("{0}：✔ 已恢复为 C 盘本地目录（原数据仍在 {1}）", d.Label, oldTarget));
                    }
                    else
                    {
                        WriteLog(d.Label + "：✘ 恢复失败，可能正被占用");
                    }
                }
                WriteLog("=== 恢复结束 ===");
            }
            finally
            {
                UpdateStatus();
                SetBusy(false);
            }
        }
    }
}
