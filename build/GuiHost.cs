using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Microsoft.PowerShell;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace ClearCGui
{
    internal static class Theme
    {
        public static readonly Color Bg = Color.FromArgb(32, 20, 22);
        public static readonly Color Sidebar = Color.FromArgb(26, 16, 18);
        public static readonly Color Card = Color.FromArgb(49, 32, 37);
        public static readonly Color CardAlt = Color.FromArgb(57, 37, 43);
        public static readonly Color Accent = Color.FromArgb(226, 60, 60);
        public static readonly Color AccentHover = Color.FromArgb(244, 82, 82);
        public static readonly Color AccentSoft = Color.FromArgb(80, 38, 43);
        public static readonly Color Text = Color.FromArgb(244, 235, 236);
        public static readonly Color Muted = Color.FromArgb(181, 161, 165);
        public static readonly Color Border = Color.FromArgb(77, 52, 58);
        public static readonly Color Green = Color.FromArgb(73, 190, 125);
        public static readonly Color Amber = Color.FromArgb(230, 173, 84);
    }

    internal static class Fmt
    {
        public static string Bytes(long bytes)
        {
            if (bytes >= 1073741824L) return (bytes / 1073741824.0).ToString("0.00") + " GB";
            if (bytes >= 1048576L) return (bytes / 1048576.0).ToString("0.0") + " MB";
            if (bytes >= 1024L) return (bytes / 1024.0).ToString("0.0") + " KB";
            return bytes.ToString() + " B";
        }
    }

    internal class ScanDb
    {
        public string version { get; set; }
        public string publishedAt { get; set; }
        public int schemaVersion { get; set; }
        public int apps { get; set; }
        public int rules { get; set; }
        public string ruleFile { get; set; }
    }

    internal class ScanStats
    {
        public int inventoryCount { get; set; }
        public int matchedApps { get; set; }
        public int highCount { get; set; }
        public long highBytes { get; set; }
        public int mediumCount { get; set; }
        public long mediumBytes { get; set; }
        public int skippedRunning { get; set; }
        public int ignoredLowApps { get; set; }
        public int genericCount { get; set; }
        public long durationMs { get; set; }
        public bool truncated { get; set; }
    }

    internal class CacheItem
    {
        public string key { get; set; }
        public string appId { get; set; }
        public string appName { get; set; }
        public string ruleId { get; set; }
        public string label { get; set; }
        public string path { get; set; }
        public string root { get; set; }
        public long sizeBytes { get; set; }
        public int files { get; set; }
        public string tier { get; set; }
        public bool deletable { get; set; }
        public string reason { get; set; }
        public bool running { get; set; }
        public bool expired { get; set; }
        public string detected { get; set; }
        public string[] never { get; set; }
        public string[] processNames { get; set; }
    }

    internal class ScanResult
    {
        public bool ok { get; set; }
        public string error { get; set; }
        public string scannedAt { get; set; }
        public ScanDb db { get; set; }
        public ScanStats stats { get; set; }
        public List<CacheItem> items { get; set; }
    }

    internal class DeleteItem
    {
        public string key { get; set; }
        public string status { get; set; }
        public string message { get; set; }
        public string path { get; set; }
        public string appName { get; set; }
        public string tier { get; set; }
        public long deletedFiles { get; set; }
        public long deletedBytes { get; set; }
        public long skippedFiles { get; set; }
        public long errors { get; set; }
    }

    internal class DeleteResult
    {
        public bool ok { get; set; }
        public string error { get; set; }
        public bool applied { get; set; }
        public int selected { get; set; }
        public long deletedFiles { get; set; }
        public long deletedBytes { get; set; }
        public long skippedFiles { get; set; }
        public long errors { get; set; }
        public string[] notes { get; set; }
        public List<DeleteItem> items { get; set; }
    }

    internal static class PsBridge
    {
        private static string _workDir;
        private static string _script;
        public static string WorkDir { get { return _workDir; } }

        private static string ReadResource(string name)
        {
            Assembly asm = Assembly.GetExecutingAssembly();
            using (Stream s = asm.GetManifestResourceStream(name))
            {
                if (s == null) throw new Exception("missing embedded resource: " + name);
                using (StreamReader r = new StreamReader(s, Encoding.UTF8))
                {
                    return r.ReadToEnd();
                }
            }
        }

        public static void Init()
        {
            string[] bases = new string[] {
                Path.GetTempPath(),
                Environment.GetEnvironmentVariable("TEMP"),
                Environment.GetEnvironmentVariable("TMP"),
                Environment.GetEnvironmentVariable("LOCALAPPDATA") == null ? null : Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA"), "Temp"),
                Environment.CurrentDirectory,
                AppDomain.CurrentDomain.BaseDirectory
            };
            Exception last = null;
            _workDir = null;
            foreach (string b in bases)
            {
                if (string.IsNullOrEmpty(b)) continue;
                try
                {
                    string d = Path.Combine(b, "ClearC-Gui-" + Guid.NewGuid().ToString("N"));
                    Directory.CreateDirectory(Path.Combine(d, "config"));
                    _workDir = d;
                    break;
                }
                catch (Exception ex) { last = ex; }
            }
            if (_workDir == null) throw new Exception("no writable work directory" + (last != null ? ": " + last.Message : ""));
            File.WriteAllText(Path.Combine(_workDir, "config", "app-rules.json"), ReadResource("app-rules.json"), new UTF8Encoding(false));
            _script = ReadResource("ClearCGui.ps1");
        }

        public static void Cleanup()
        {
            try
            {
                if (!string.IsNullOrEmpty(_workDir) && Directory.Exists(_workDir)) Directory.Delete(_workDir, true);
            }
            catch { }
        }

        public static string Invoke(string action, string selectionFile)
        {
            if (string.IsNullOrEmpty(_script)) throw new Exception("GUI PowerShell script was not initialized");
            InitialSessionState iss = InitialSessionState.CreateDefault();
            try { iss.ExecutionPolicy = ExecutionPolicy.Bypass; } catch { }
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    ps.AddScript(_script).AddArgument(_workDir).AddArgument(action).AddArgument(selectionFile ?? "");
                    var results = ps.Invoke();
                    if (ps.HadErrors)
                    {
                        string msg = "";
                        foreach (var e in ps.Streams.Error)
                        {
                            msg = e.ToString();
                            break;
                        }
                        if (string.IsNullOrEmpty(msg)) msg = "PowerShell action failed";
                        throw new Exception(msg);
                    }
                    StringBuilder sb = new StringBuilder();
                    foreach (var o in results)
                    {
                        if (o != null) sb.Append(o.ToString());
                    }
                    return sb.ToString().Trim();
                }
            }
        }
    }

    internal class RoundedPanel : Panel
    {
        public int Radius { get; set; }
        public Color BorderColor { get; set; }
        public RoundedPanel()
        {
            Radius = 18;
            BorderColor = Color.Transparent;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
        }
        public static GraphicsPath RoundRect(Rectangle rect, int radius)
        {
            int r = Math.Max(0, Math.Min(radius, Math.Min(rect.Width, rect.Height) / 2));
            GraphicsPath p = new GraphicsPath();
            if (r <= 0) { p.AddRectangle(rect); return p; }
            int d = r * 2;
            p.AddArc(rect.X, rect.Y, d, d, 180, 90);
            p.AddArc(rect.Right - d, rect.Y, d, d, 270, 90);
            p.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
            p.AddArc(rect.X, rect.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            if (Width <= 0 || Height <= 0) return;
            using (GraphicsPath p = RoundRect(new Rectangle(0, 0, Width, Height), Radius))
            {
                Region old = Region;
                Region = new Region(p);
                if (old != null) old.Dispose();
            }
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (BorderColor.A > 0)
            {
                e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                using (GraphicsPath p = RoundRect(new Rectangle(1, 1, Width - 3, Height - 3), Radius))
                using (Pen pen = new Pen(BorderColor, 1f))
                {
                    e.Graphics.DrawPath(pen, p);
                }
            }
        }
    }

    internal class RoundButton : Button
    {
        public int Radius { get; set; }
        public RoundButton()
        {
            Radius = 14;
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            UseVisualStyleBackColor = false;
            Cursor = Cursors.Hand;
            TabStop = false;
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }
        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            if (Width <= 0 || Height <= 0) return;
            using (GraphicsPath p = RoundedPanel.RoundRect(new Rectangle(0, 0, Width, Height), Radius))
            {
                Region old = Region;
                Region = new Region(p);
                if (old != null) old.Dispose();
            }
        }
    }

    internal class LogoBox : Control
    {
        public LogoBox()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            Size = new Size(64, 64);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (GraphicsPath p = RoundedPanel.RoundRect(r, 22))
            using (LinearGradientBrush b = new LinearGradientBrush(r, Color.FromArgb(238, 70, 70), Color.FromArgb(115, 35, 44), 45f))
            {
                e.Graphics.FillPath(b, p);
                using (Pen pen = new Pen(Color.FromArgb(120, 255, 255, 255), 1.5f)) e.Graphics.DrawPath(pen, p);
            }
            using (Font f = new Font("Segoe UI", 42f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (SolidBrush br = new SolidBrush(Color.White))
            using (StringFormat sf = new StringFormat())
            {
                sf.Alignment = StringAlignment.Center;
                sf.LineAlignment = StringAlignment.Center;
                e.Graphics.DrawString("C", f, br, new RectangleF(0, -3, Width, Height), sf);
            }
        }
    }

    internal class DarkScrollBar : Control
    {
        public int Maximum { get; private set; }
        public int Viewport { get; private set; }
        public int Value { get; private set; }
        public event EventHandler ValueChanged;
        private bool _dragging;
        private int _dragOffset;
        private bool _hover;

        public DarkScrollBar()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            BackColor = Theme.Bg;
            Width = 18;
            TabStop = false;
            Cursor = Cursors.Default;
        }

        public void SetRange(int contentHeight, int viewport)
        {
            int vp = Math.Max(1, viewport);
            int max = Math.Max(0, contentHeight - vp);
            Viewport = vp;
            Maximum = max;
            if (Value > max) Value = max;
            Invalidate();
        }

        public void SetValueSilent(int v)
        {
            int nv = Math.Max(0, Math.Min(Maximum, v));
            if (nv != Value) { Value = nv; Invalidate(); }
        }

        private Rectangle TrackRect
        {
            get { return new Rectangle(5, 3, Math.Max(6, Width - 10), Math.Max(1, Height - 6)); }
        }

        private Rectangle ThumbRect()
        {
            Rectangle t = TrackRect;
            if (Maximum <= 0) return new Rectangle(t.X, t.Y, t.Width, t.Height);
            double ratio = (double)Viewport / (double)Math.Max(1, Viewport + Maximum);
            int h = Math.Max(30, (int)Math.Round(t.Height * ratio));
            if (h > t.Height) h = t.Height;
            int y = t.Y + (int)Math.Round((t.Height - h) * ((double)Value / (double)Maximum));
            return new Rectangle(t.X, y, t.Width, h);
        }

        private void SetValueFromUser(int v)
        {
            int nv = Math.Max(0, Math.Min(Maximum, v));
            if (nv == Value) return;
            Value = nv;
            Invalidate();
            EventHandler h = ValueChanged;
            if (h != null) h(this, EventArgs.Empty);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            e.Graphics.Clear(BackColor);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle track = TrackRect;
            using (GraphicsPath tp = RoundedPanel.RoundRect(track, track.Width / 2))
            using (SolidBrush tb = new SolidBrush(Color.FromArgb(48, 31, 35)))
            {
                e.Graphics.FillPath(tb, tp);
            }
            if (Maximum <= 0) return;
            Rectangle thumb = ThumbRect();
            using (GraphicsPath p = RoundedPanel.RoundRect(thumb, thumb.Width / 2))
            using (SolidBrush b = new SolidBrush(_dragging || _hover ? Theme.Accent : Color.FromArgb(128, 94, 101)))
            {
                e.Graphics.FillPath(b, p);
            }
        }

        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button != MouseButtons.Left || Maximum <= 0) return;
            Rectangle thumb = ThumbRect();
            if (thumb.Contains(e.Location))
            {
                _dragging = true;
                _dragOffset = e.Y - thumb.Y;
                Capture = true;
            }
            else
            {
                Rectangle track = TrackRect;
                double frac = (double)(e.Y - track.Y - 15) / (double)Math.Max(1, track.Height - 30);
                SetValueFromUser((int)Math.Round(Math.Max(0, Math.Min(1, frac)) * Maximum));
            }
            Invalidate();
        }
        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (!_dragging) return;
            Rectangle track = TrackRect;
            Rectangle thumb = ThumbRect();
            int range = Math.Max(1, track.Height - thumb.Height);
            int y = Math.Max(track.Y, Math.Min(track.Y + range, e.Y - _dragOffset));
            double frac = (double)(y - track.Y) / (double)range;
            SetValueFromUser((int)Math.Round(frac * Maximum));
        }
        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            if (_dragging) { _dragging = false; Capture = false; Invalidate(); }
        }
        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            if (Maximum <= 0) return;
            SetValueFromUser(Value - Math.Sign(e.Delta) * 96);
            if (e is HandledMouseEventArgs) ((HandledMouseEventArgs)e).Handled = true;
        }
    }

    internal class RowBinding
    {
        public CacheItem Item;
        public CheckBox Box;
        public Panel Row;
        public Label NameLabel;
        public Label PathLabel;
        public Label SizeLabel;
        public Label TierLabel;
        public AppGroup Group;
    }

    internal class AppGroup
    {
        public RoundedPanel Card;
        public CheckBox HeaderCheck;
        public Label TotalLabel;
        public List<RowBinding> Rows = new List<RowBinding>();
        public string AppId;
        public string AppName;
        public Label Chevron;
        public Label NameLabel;
        public bool Expanded = true;
    }

    internal class MainForm : Form, IMessageFilter
    {
        private const string AppVersion = "1.1.0";
        private readonly string _version = AppVersion;
        private readonly List<AppGroup> _groups = new List<AppGroup>();
        private readonly List<RowBinding> _rows = new List<RowBinding>();
        private readonly Dictionary<string, Label> _statValues = new Dictionary<string, Label>();
        private Panel _listPanel;
        private int _scrollValue;
        private Panel _listHost;
        private DarkScrollBar _listScroll;
        private bool _syncingScroll;
        private Label _headerCount;
        private Label _lowLabel;
        private Label _toggleAll;
        private Label _scanStatus;
        private Label _cleanStatus;
        private RoundButton _cleanButton;
        private RoundButton _refreshButton;
        private CheckBox _selectHigh;
        private Panel _header;
        private ScanResult _current;
        private bool _scanning;
        private bool _deleting;
        private bool _syncing;
        private string _lastLog = "暂无清理记录。";

        public MainForm()
        {
            Text = "ClearC";
            ClientSize = new Size(1120, 720);
            MinimumSize = new Size(1000, 700);
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.None;
            BackColor = Theme.Bg;
            ForeColor = Theme.Text;
            Font = new Font("Microsoft YaHei UI", 9f);
            AutoScaleMode = AutoScaleMode.None;
            DoubleBuffered = true;
            KeyPreview = true;
            BuildUi();
            Shown += delegate { StartScan(); };
            Resize += delegate { RelayoutGroups(); };
            Application.AddMessageFilter(this);
        }

        private static Label MakeLabel(string text, float size, Color color, bool bold)
        {
            Label l = new Label();
            l.Text = text;
            l.AutoSize = true;
            l.ForeColor = color;
            l.BackColor = Color.Transparent;
            l.Font = new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular);
            l.Margin = new Padding(0);
            return l;
        }

        private void BuildUi()
        {
            TableLayoutPanel root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.ColumnCount = 1;
            root.RowCount = 2;
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 34f));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
            root.BackColor = Theme.Bg;
            root.Margin = new Padding(0);
            root.Padding = new Padding(0);
            Controls.Add(root);

            root.Controls.Add(BuildTitleBar(), 0, 0);

            Panel content = new Panel();
            content.Dock = DockStyle.Fill;
            content.BackColor = Theme.Bg;
            content.Padding = new Padding(8, 6, 8, 8);
            root.Controls.Add(content, 0, 1);

            TableLayoutPanel grid = new TableLayoutPanel();
            grid.Dock = DockStyle.Fill;
            grid.ColumnCount = 3;
            grid.RowCount = 1;
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 200f));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 300f));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
            grid.BackColor = Theme.Bg;
            grid.Margin = new Padding(0);
            grid.Padding = new Padding(0);
            content.Controls.Add(grid);

            grid.Controls.Add(BuildSidebar(), 0, 0);
            grid.Controls.Add(BuildMiddle(), 1, 0);
            grid.Controls.Add(BuildRight(), 2, 0);
        }

        private Panel BuildTitleBar()
        {
            Panel bar = new Panel();
            bar.Dock = DockStyle.Fill;
            bar.BackColor = Theme.Sidebar;
            bar.Margin = new Padding(0);
            Label title = MakeLabel("ClearC", 10.5f, Theme.Text, true);
            title.Location = new Point(12, 6);
            title.Font = new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold);
            bar.Controls.Add(title);
            Label ver = MakeLabel("Ver." + _version, 8.5f, Theme.Muted, false);
            ver.Location = new Point(100, 9);
            bar.Controls.Add(ver);

            Label min = MakeTitleButton("—");
            Label max = MakeTitleButton("□");
            Label close = MakeTitleButton("✕");
            min.Click += delegate { WindowState = FormWindowState.Minimized; };
            max.Click += delegate { ToggleMaximize(); };
            close.Click += delegate { Close(); };
            bar.Controls.Add(min); bar.Controls.Add(max); bar.Controls.Add(close);
            bar.Resize += delegate
            {
                int w = bar.ClientSize.Width;
                close.Location = new Point(w - 40, 0);
                max.Location = new Point(w - 80, 0);
                min.Location = new Point(w - 120, 0);
            };
            MouseEventHandler drag = delegate(object s, MouseEventArgs e)
            {
                if (e.Button == MouseButtons.Left)
                {
                    ReleaseCapture();
                    SendMessage(Handle, 0xA1, (IntPtr)0x2, IntPtr.Zero);
                }
            };
            bar.MouseDown += drag;
            title.MouseDown += drag;
            ver.MouseDown += drag;
            return bar;
        }

        private Label MakeTitleButton(string text)
        {
            Label l = new Label();
            l.Text = text;
            l.AutoSize = false;
            l.Size = new Size(40, 34);
            l.TextAlign = ContentAlignment.MiddleCenter;
            l.ForeColor = Theme.Text;
            l.BackColor = Theme.Sidebar;
            l.Font = new Font("Segoe UI", 9f);
            l.Cursor = Cursors.Hand;
            l.MouseEnter += delegate { l.BackColor = Color.FromArgb(60, 38, 43); };
            l.MouseLeave += delegate { l.BackColor = Theme.Sidebar; };
            return l;
        }

        private void ToggleMaximize()
        {
            if (WindowState == FormWindowState.Maximized)
            {
                WindowState = FormWindowState.Normal;
            }
            else
            {
                MaximizedBounds = Screen.FromControl(this).WorkingArea;
                WindowState = FormWindowState.Maximized;
            }
        }

        private Panel BuildSidebar()
        {
            Panel outer = new Panel();
            outer.Dock = DockStyle.Fill;
            outer.BackColor = Theme.Sidebar;
            outer.Margin = new Padding(0, 0, 8, 0);
            outer.Padding = new Padding(0);

            FlowLayoutPanel nav = new FlowLayoutPanel();
            nav.Dock = DockStyle.Fill;
            nav.FlowDirection = FlowDirection.TopDown;
            nav.WrapContents = false;
            nav.AutoScroll = false;
            nav.BackColor = Theme.Sidebar;
            nav.Padding = new Padding(12, 10, 12, 12);
            outer.Controls.Add(nav);

            LogoBox logo = new LogoBox();
            logo.Margin = new Padding(2, 0, 0, 10);
            nav.Controls.Add(logo);

            Label title = MakeLabel("ClearC", 15f, Theme.Text, true);
            title.Margin = new Padding(2, 0, 0, 2);
            nav.Controls.Add(title);
            Label sub = MakeLabel("C 盘缓存清理", 8.5f, Theme.Muted, false);
            sub.Margin = new Padding(3, 0, 0, 2);
            nav.Controls.Add(sub);
            Label ver = MakeLabel("Ver." + _version + " · 预览版", 8f, Theme.Muted, false);
            ver.Margin = new Padding(3, 0, 0, 16);
            nav.Controls.Add(ver);

            nav.Controls.Add(MakeNav("▦  缓存扫描", true, delegate { }));
            nav.Controls.Add(MakeNav("▤  规则库", false, (s, e) => ShowRulesInfo()));
            nav.Controls.Add(MakeNav("☰  清理日志", false, (s, e) => ShowLog()));
            nav.Controls.Add(MakeNav("⚙  设置", false, (s, e) => ShowSettings()));
            Panel spacer = new Panel();
            spacer.Size = new Size(10, 14);
            spacer.Margin = new Padding(0, 0, 0, 8);
            spacer.BackColor = Theme.Sidebar;
            nav.Controls.Add(spacer);
            nav.Controls.Add(MakeNav("⏻  退出", false, delegate { Close(); }));
            return outer;
        }

        private RoundButton MakeNav(string text, bool selected, EventHandler click)
        {
            RoundButton b = new RoundButton();
            b.Text = text;
            b.Width = 166;
            b.Height = 38;
            b.Margin = new Padding(0, 0, 0, 5);
            b.Radius = 14;
            b.TextAlign = ContentAlignment.MiddleLeft;
            b.Padding = new Padding(11, 0, 0, 0);
            b.Font = new Font("Microsoft YaHei UI", 9.5f, selected ? FontStyle.Bold : FontStyle.Regular);
            b.FlatAppearance.MouseOverBackColor = Color.FromArgb(60, 38, 43);
            if (selected)
            {
                b.BackColor = Theme.AccentSoft;
                b.ForeColor = Color.White;
            }
            else
            {
                b.BackColor = Theme.Sidebar;
                b.ForeColor = Theme.Text;
            }
            b.Click += click;
            return b;
        }

        private Control BuildMiddle()
        {
            TableLayoutPanel mid = new TableLayoutPanel();
            mid.Dock = DockStyle.Fill;
            mid.ColumnCount = 1;
            mid.RowCount = 3;
            mid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            mid.RowStyles.Add(new RowStyle(SizeType.Absolute, 64f));
            mid.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
            mid.RowStyles.Add(new RowStyle(SizeType.Absolute, 38f));
            mid.BackColor = Theme.Bg;
            mid.Margin = new Padding(0, 0, 8, 0);
            mid.Padding = new Padding(0);

            _header = new Panel();
            _header.Dock = DockStyle.Fill;
            _header.BackColor = Theme.Bg;
            _header.Margin = new Padding(0);
            Label title = MakeLabel("软件缓存", 15f, Theme.Text, true);
            title.Location = new Point(2, 0);
            _header.Controls.Add(title);
            Label sub = MakeLabel("按软件分组 · 仅显示高/中置信度 · 不扫全盘", 8.2f, Theme.Muted, false);
            sub.Location = new Point(3, 32);
            _header.Controls.Add(sub);
            _headerCount = MakeLabel("", 9f, Theme.Text, false);
            _headerCount.AutoSize = false;
            _headerCount.Size = new Size(140, 24);
            _headerCount.TextAlign = ContentAlignment.MiddleRight;
            _headerCount.Location = new Point(300, 6);
            _header.Controls.Add(_headerCount);
            _selectHigh = new CheckBox();
            _selectHigh.Text = "全选高置信度";
            _selectHigh.AutoSize = true;
            _selectHigh.ForeColor = Theme.Text;
            _selectHigh.BackColor = Theme.Bg;
            _selectHigh.FlatStyle = FlatStyle.Flat;
            _selectHigh.Font = new Font("Microsoft YaHei UI", 8.5f);
            AutoScaleMode = AutoScaleMode.None;
            _selectHigh.Enabled = false;
            _selectHigh.Location = new Point(300, 34);
            _selectHigh.CheckedChanged += delegate
            {
                if (_syncing) return;
                _syncing = true;
                foreach (RowBinding r in _rows)
                {
                    if (r.Item.tier == "high" && r.Item.deletable) r.Box.Checked = _selectHigh.Checked;
                }
                _syncing = false;
                foreach (AppGroup g in _groups) UpdateGroupHeader(g);
                UpdateSelectionState();
            };
            _header.Controls.Add(_selectHigh);
            _toggleAll = MakeLabel("全部折叠", 8.5f, Theme.Muted, false);
            _toggleAll.Cursor = Cursors.Hand;
            _toggleAll.Location = new Point(200, 6);
            _toggleAll.Click += delegate { ToggleAllGroups(); };
            _header.Controls.Add(_toggleAll);
            _header.Resize += delegate
            {
                _headerCount.Location = new Point(Math.Max(180, _header.ClientSize.Width - 150), 6);
                _selectHigh.Location = new Point(Math.Max(160, _header.ClientSize.Width - 150), 34);
                _toggleAll.Location = new Point(Math.Max(20, _header.ClientSize.Width - 270), 6);
            };
            mid.Controls.Add(_header, 0, 0);

            _listPanel = new Panel();
            _listPanel.Dock = DockStyle.Fill;
            _listPanel.BackColor = Theme.Bg;
            _listPanel.Margin = new Padding(0);
            _listPanel.Padding = new Padding(0);
            _listPanel.Resize += delegate { RelayoutGroups(); };

            _listHost = new Panel();
            _listHost.Dock = DockStyle.Fill;
            _listHost.BackColor = Theme.Bg;
            _listHost.Margin = new Padding(0);
            _listHost.Controls.Add(_listPanel);
            _listScroll = new DarkScrollBar();
            _listScroll.Visible = false;
            _listHost.Controls.Add(_listScroll);
            _listScroll.BringToFront();
            _listHost.Resize += delegate { PositionListScroll(); };
            _listScroll.ValueChanged += delegate
            {
                if (_syncingScroll) return;
                ScrollTo(_listScroll.Value);
            };
            mid.Controls.Add(_listHost, 0, 1);

            _lowLabel = MakeLabel("尚未扫描。", 8.5f, Theme.Muted, false);
            _lowLabel.Dock = DockStyle.Fill;
            _lowLabel.AutoSize = false;
            _lowLabel.TextAlign = ContentAlignment.MiddleLeft;
            _lowLabel.Margin = new Padding(2, 0, 0, 0);
            mid.Controls.Add(_lowLabel, 0, 2);

            return mid;
        }

        private Control BuildRight()
        {
            FlowLayoutPanel right = new FlowLayoutPanel();
            right.Dock = DockStyle.Fill;
            right.FlowDirection = FlowDirection.TopDown;
            right.WrapContents = false;
            right.AutoScroll = true;
            right.BackColor = Theme.Bg;
            right.Padding = new Padding(0, 0, 2, 0);
            right.Margin = new Padding(0);

            RoundedPanel controlCard = MakeCard("清理控制", 146);
            _cleanButton = new RoundButton();
            _cleanButton.Text = "清理所选";
            _cleanButton.Location = new Point(14, 40);
            _cleanButton.Size = new Size(154, 44);
            _cleanButton.BackColor = Theme.Accent;
            _cleanButton.ForeColor = Color.White;
            _cleanButton.Font = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold);
            _cleanButton.FlatAppearance.MouseOverBackColor = Theme.AccentHover;
            _cleanButton.Enabled = false;
            _cleanButton.Click += async (s, e) => { await CleanSelected(); };
            controlCard.Controls.Add(_cleanButton);

            _refreshButton = new RoundButton();
            _refreshButton.Text = "重新扫描";
            _refreshButton.Location = new Point(176, 40);
            _refreshButton.Size = new Size(94, 44);
            _refreshButton.BackColor = Theme.CardAlt;
            _refreshButton.ForeColor = Theme.Text;
            _refreshButton.Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold);
            _refreshButton.FlatAppearance.MouseOverBackColor = Color.FromArgb(80, 54, 60);
            _refreshButton.Click += async (s, e) => { await StartScan(); };
            controlCard.Controls.Add(_refreshButton);

            _cleanStatus = MakeLabel("正在准备扫描…", 8.5f, Theme.Muted, false);
            _cleanStatus.AutoSize = false;
            _cleanStatus.Size = new Size(256, 48);
            _cleanStatus.Location = new Point(14, 90);
            _cleanStatus.TextAlign = ContentAlignment.MiddleLeft;
            controlCard.Controls.Add(_cleanStatus);
            right.Controls.Add(controlCard);

            RoundedPanel statsCard = MakeCard("扫描摘要", 236);
            AddStatRow(statsCard, 42, "software", "软件清单");
            AddStatRow(statsCard, 70, "high", "高置信度");
            AddStatRow(statsCard, 98, "medium", "中置信度");
            AddStatRow(statsCard, 126, "ignored", "已忽略低置信度");
            AddStatRow(statsCard, 154, "running", "运行中跳过");
            AddStatRow(statsCard, 182, "db", "规则库");
            _scanStatus = MakeLabel("上次扫描：—", 8f, Theme.Muted, false);
            _scanStatus.AutoSize = false;
            _scanStatus.Size = new Size(256, 20);
            _scanStatus.Location = new Point(14, 210);
            statsCard.Controls.Add(_scanStatus);
            right.Controls.Add(statsCard);

            RoundedPanel safeCard = MakeCard("安全边界", 230);
            Label safe = MakeLabel(
                "• 只读软件清单与规则命中的缓存目录，不扫全盘\r\n" +
                "• 不碰聊天记录、草稿、存档、登录态、Office 文档与源码\r\n" +
                "• 高置信度默认推荐，仍需你确认才删除\r\n" +
                "• 中置信度默认不选；低置信度直接忽略",
                8.5f, Theme.Muted, false);
            safe.AutoSize = false;
            safe.Size = new Size(256, 184);
            safe.Location = new Point(14, 40);
            safeCard.Controls.Add(safe);
            right.Controls.Add(safeCard);

            return right;
        }

        private RoundedPanel MakeCard(string title, int height)
        {
            RoundedPanel card = new RoundedPanel();
            card.Width = 284;
            card.Height = height;
            card.BackColor = Theme.Card;
            card.BorderColor = Theme.Border;
            card.Radius = 18;
            card.Margin = new Padding(0, 0, 0, 8);
            card.Padding = new Padding(0);
            Label l = MakeLabel(title, 10.5f, Theme.Text, true);
            l.Location = new Point(14, 11);
            card.Controls.Add(l);
            return card;
        }

        private void AddStatRow(RoundedPanel card, int y, string key, string label)
        {
            Label l = MakeLabel(label, 9f, Theme.Muted, false);
            l.AutoSize = false;
            l.Size = new Size(124, 22);
            l.Location = new Point(12, y);
            l.TextAlign = ContentAlignment.MiddleLeft;
            card.Controls.Add(l);
            Label v = MakeLabel("—", 9f, Theme.Text, false);
            v.AutoSize = false;
            v.Size = new Size(142, 22);
            v.Location = new Point(132, y);
            v.TextAlign = ContentAlignment.MiddleRight;
            card.Controls.Add(v);
            _statValues[key] = v;
        }

        private void UpdateStats(ScanResult res)
        {
            if (res == null || res.stats == null) return;
            _statValues["software"].Text = res.stats.inventoryCount + " 个";
            _statValues["high"].Text = res.stats.highCount + " 项 · " + Fmt.Bytes(res.stats.highBytes);
            _statValues["medium"].Text = res.stats.mediumCount + " 项 · " + Fmt.Bytes(res.stats.mediumBytes);
            _statValues["ignored"].Text = res.stats.ignoredLowApps + " 个应用";
            _statValues["running"].Text = res.stats.skippedRunning + " 项";
            _statValues["db"].Text = (res.db != null ? res.db.version : "—");
            _scanStatus.Text = "上次扫描：" + (res.scannedAt ?? "—") + " · " + (res.stats.durationMs) + " ms";
            _headerCount.Text = res.stats.highCount + " 高 / " + res.stats.mediumCount + " 中";
            _lowLabel.Text = "已忽略 " + res.stats.ignoredLowApps + " 个低置信度应用" +
                (res.stats.genericCount > 0 ? " · 通用匹配 " + res.stats.genericCount + " 项（中置信度）" : "") +
                (res.stats.truncated ? " · 已截断" : "");
            _scanStatus.Text = "上次扫描：" + (res.scannedAt ?? "—") + " · " + res.stats.durationMs + " ms" +
                (res.stats.matchedApps > 0 ? " · 匹配 " + res.stats.matchedApps + " 个软件家族" : "");
        }

        private async Task StartScan()
        {
            if (_scanning || _deleting) return;
            _scanning = true;
            _refreshButton.Enabled = false;
            _cleanButton.Enabled = false;
            _selectHigh.Enabled = false;
            _cleanStatus.Text = "正在读取软件清单与规则候选…";
            _lowLabel.Text = "正在扫描（只读，不会删除任何文件）…";
            _headerCount.Text = "";
            _syncing = true;
            _selectHigh.Checked = false;
            _syncing = false;
            ClearGroups();
            string error = null;
            ScanResult res = null;
            try
            {
                string json = await Task.Run(() => PsBridge.Invoke("scan", null));
                JavaScriptSerializer ser = new JavaScriptSerializer();
                ser.MaxJsonLength = 16 * 1024 * 1024;
                res = ser.Deserialize<ScanResult>(json);
                if (res == null) error = "扫描返回为空";
                else if (!res.ok) error = res.error ?? "扫描失败";
            }
            catch (Exception ex)
            {
                error = ex.Message;
            }
            _scanning = false;
            _refreshButton.Enabled = true;
            if (IsDisposed) return;
            if (error != null)
            {
                _cleanStatus.Text = "扫描失败";
                _lowLabel.Text = "扫描失败：" + error;
                MessageBox.Show(this, "扫描失败：\n" + error, "ClearC", MessageBoxButtons.OK, MessageBoxIcon.Error);
                UpdateButtons();
                return;
            }
            _current = res;
            Populate(res);
            UpdateStats(res);
            _cleanStatus.Text = res.stats.highCount > 0
                ? "高置信度项已默认选中；中置信度需手动勾选。"
                : "未发现高置信度项；可展开中置信度后手动选择。";
            UpdateButtons();
        }

        private void ClearGroups()
        {
            _syncing = true;
            _groups.Clear();
            _rows.Clear();
            if (_listPanel != null)
            {
                foreach (Control c in _listPanel.Controls) c.Dispose();
                _listPanel.Controls.Clear();
            }
            _syncing = false;
        }

        private void Populate(ScanResult res)
        {
            ClearGroups();
            List<CacheItem> items = res.items ?? new List<CacheItem>();
            var grouped = items.GroupBy(x => x.ruleId == "generic" ? "generic" : (x.appId ?? x.appName ?? "unknown"))
                .Select(g => new { Key = g.Key, Items = g.ToList(), Name = g.Key == "generic" ? "通用匹配（中置信度）" : (g.First().appName ?? g.Key) })
                .OrderByDescending(g => g.Items.Any(i => i.tier == "high"))
                .ThenBy(g => g.Key == "generic" ? 1 : 0)
                .ThenByDescending(g => g.Items.Sum(i => i.sizeBytes))
                .ToList();
            _syncing = true;
            foreach (var g in grouped)
            {
                AppGroup group = CreateGroup(g.Key, g.Name, g.Items);
                _groups.Add(group);
                _listPanel.Controls.Add(group.Card);
            }
            _syncing = false;
            foreach (AppGroup g in _groups) UpdateGroupHeader(g);
            UpdateToggleAllText();
            _scrollValue = 0;
            _listScroll.SetValueSilent(0);
            RelayoutGroups();
            UpdateScrollBar();
            UpdateSelectionState();
        }

        private AppGroup CreateGroup(string appId, string appName, List<CacheItem> items)
        {
            AppGroup g = new AppGroup();
            g.AppId = appId;
            g.AppName = appName;
            g.Card = new RoundedPanel();
            g.Card.Width = 700;
            g.Expanded = items.Any(i => i.tier == "high");
            g.Card.Height = g.Expanded ? 48 + items.Count * 46 + 8 : 48;
            g.Card.BackColor = Theme.Card;
            g.Card.BorderColor = Theme.Border;
            g.Card.Radius = 16;
            g.Card.Margin = new Padding(0, 0, 0, 10);
            g.Card.Padding = new Padding(0);

            g.HeaderCheck = new CheckBox();
            g.HeaderCheck.ThreeState = true;
            g.HeaderCheck.AutoSize = false;
            g.HeaderCheck.Size = new Size(20, 22);
            g.HeaderCheck.Location = new Point(14, 11);
            g.HeaderCheck.BackColor = Theme.Card;
            g.HeaderCheck.ForeColor = Theme.Text;
            g.HeaderCheck.FlatStyle = FlatStyle.Flat;
            g.HeaderCheck.TabStop = false;
            g.Card.Controls.Add(g.HeaderCheck);

            Label name = MakeLabel(appName, 10.5f, Theme.Text, true);
            name.AutoSize = false;
            name.AutoEllipsis = true;
            name.Size = new Size(300, 24);
            name.TextAlign = ContentAlignment.MiddleLeft;
            name.Location = new Point(44, 9);
            g.NameLabel = name;
            name.BackColor = Theme.Card;
            g.Card.Controls.Add(name);

            g.TotalLabel = MakeLabel("", 8.5f, Theme.Muted, false);
            g.TotalLabel.AutoSize = false;
            g.TotalLabel.Size = new Size(220, 24);
            g.TotalLabel.TextAlign = ContentAlignment.MiddleRight;
            g.TotalLabel.Location = new Point(400, 9);
            g.TotalLabel.BackColor = Theme.Card;
            g.Card.Controls.Add(g.TotalLabel);

            g.Chevron = MakeLabel(g.Expanded ? "收起" : "展开", 8f, Theme.Muted, false);
            g.Chevron.AutoSize = false;
            g.Chevron.Size = new Size(42, 24);
            g.Chevron.TextAlign = ContentAlignment.MiddleRight;
            g.Chevron.Location = new Point(350, 9);
            g.Chevron.BackColor = Theme.Card;
            g.Card.Controls.Add(g.Chevron);

            byte[] none = new byte[0];
            int index = 0;
            foreach (CacheItem item in items)
            {
                Panel row = new Panel();
                row.Height = 44;
                row.Width = 684;
                row.BackColor = Theme.Card;
                row.Location = new Point(8, 44 + index * 46);
                row.Visible = g.Expanded;
                g.Card.Controls.Add(row);

                CheckBox cb = new CheckBox();
                cb.AutoSize = false;
                cb.Size = new Size(20, 22);
                cb.Location = new Point(8, 10);
                cb.BackColor = Theme.Card;
                cb.ForeColor = Theme.Text;
                cb.FlatStyle = FlatStyle.Flat;
                cb.Enabled = item.deletable;
                cb.TabStop = false;
                row.Controls.Add(cb);

                Label nameLabel = MakeLabel(item.label ?? item.ruleId ?? "缓存", 9.5f,
                    item.deletable ? Theme.Text : Theme.Muted, false);
                nameLabel.BackColor = Theme.Card;
                nameLabel.Location = new Point(36, 4);
                row.Controls.Add(nameLabel);

                Label pathLabel = MakeLabel(item.path ?? "", 8f, Theme.Muted, false);
                pathLabel.AutoSize = false;
                pathLabel.AutoEllipsis = true;
                pathLabel.Size = new Size(420, 18);
                pathLabel.Location = new Point(36, 22);
                pathLabel.BackColor = Theme.Card;
                row.Controls.Add(pathLabel);

                Label sizeLabel = MakeLabel(Fmt.Bytes(item.sizeBytes), 9f, Theme.Text, false);
                sizeLabel.AutoSize = false;
                sizeLabel.Size = new Size(86, 20);
                sizeLabel.TextAlign = ContentAlignment.MiddleRight;
                sizeLabel.Location = new Point(580, 5);
                sizeLabel.BackColor = Theme.Card;
                row.Controls.Add(sizeLabel);

                Label tierLabel = MakeLabel(item.tier == "high" ? "高" : "中", 8f, Theme.Bg, true);
                tierLabel.AutoSize = false;
                tierLabel.Size = new Size(42, 20);
                tierLabel.TextAlign = ContentAlignment.MiddleCenter;
                tierLabel.Location = new Point(672, 11);
                tierLabel.BackColor = item.tier == "high" ? Theme.Green : Theme.Amber;
                row.Controls.Add(tierLabel);

                ToolTip tip = new ToolTip();
                tip.AutoPopDelay = 12000;
                tip.InitialDelay = 350;
                tip.ReshowDelay = 100;
                tip.SetToolTip(row, (item.path ?? "") + "\r\n" + (item.reason ?? "") + "\r\n规则: " + (item.ruleId ?? ""));
                tip.SetToolTip(nameLabel, (item.reason ?? "") + "\r\n检测: " + (item.detected ?? ""));

                RowBinding binding = new RowBinding();
                binding.Item = item;
                binding.Box = cb;
                binding.Row = row;
                binding.NameLabel = nameLabel;
                binding.PathLabel = pathLabel;
                binding.SizeLabel = sizeLabel;
                binding.TierLabel = tierLabel;
                binding.Group = g;
                g.Rows.Add(binding);
                _rows.Add(binding);

                cb.Checked = (item.tier == "high" && item.deletable);
                cb.CheckedChanged += delegate
                {
                    if (_syncing) return;
                    UpdateGroupHeader(binding.Group);
                    UpdateSelectionState();
                };
                index++;
            }

            g.HeaderCheck.CheckedChanged += delegate
            {
                if (_syncing) return;
                bool target = (g.HeaderCheck.CheckState == CheckState.Checked);
                _syncing = true;
                foreach (RowBinding r in g.Rows)
                {
                    if (r.Item.deletable) r.Box.Checked = target;
                }
                _syncing = false;
                UpdateGroupHeader(g);
                UpdateSelectionState();
            };
            EventHandler toggle = delegate { ToggleGroup(g); };
            name.Click += toggle;
            g.Chevron.Click += toggle;
            g.TotalLabel.Click += toggle;
            return g;
        }

        private void ToggleGroup(AppGroup g)
        {
            SetGroupExpanded(g, !g.Expanded);
        }

        private void SetGroupExpanded(AppGroup g, bool expanded)
        {
            if (g == null || g.Expanded == expanded) return;
            g.Expanded = expanded;
            g.Chevron.Text = expanded ? "收起" : "展开";
            foreach (RowBinding r in g.Rows) r.Row.Visible = expanded;
            g.Card.Height = expanded ? 48 + g.Rows.Count * 46 + 8 : 48;
            UpdateToggleAllText();
            RelayoutGroups();
            UpdateScrollBar();
        }

        private void UpdateToggleAllText()
        {
            if (_toggleAll == null) return;
            bool any = _groups.Any(g => g.Expanded);
            _toggleAll.Text = any ? "全部折叠" : "全部展开";
        }

        private void ToggleAllGroups()
        {
            bool target = !_groups.Any(g => g.Expanded);
            foreach (AppGroup g in _groups)
            {
                g.Expanded = target;
                if (g.Chevron != null) g.Chevron.Text = target ? "收起" : "展开";
                foreach (RowBinding r in g.Rows) r.Row.Visible = target;
                g.Card.Height = target ? 48 + g.Rows.Count * 46 + 8 : 48;
            }
            _scrollValue = 0;
            _listScroll.SetValueSilent(0);
            UpdateToggleAllText();
            RelayoutGroups();
            UpdateScrollBar();
        }

        private void UpdateGroupHeader(AppGroup g)
        {
            if (g == null) return;
            int total = 0, checkedCount = 0;
            foreach (RowBinding r in g.Rows)
            {
                if (!r.Item.deletable) continue;
                total++;
                if (r.Box.Checked) checkedCount++;
            }
            bool old = _syncing;
            _syncing = true;
            if (total == 0) g.HeaderCheck.CheckState = CheckState.Unchecked;
            else if (checkedCount == 0) g.HeaderCheck.CheckState = CheckState.Unchecked;
            else if (checkedCount == total) g.HeaderCheck.CheckState = CheckState.Checked;
            else g.HeaderCheck.CheckState = CheckState.Indeterminate;
            _syncing = old;
            long bytes = 0;
            foreach (CacheItem it in g.Rows.Select(r => r.Item)) bytes += it.sizeBytes;
            g.TotalLabel.Text = g.Rows.Count + " 项 · " + Fmt.Bytes(bytes) + " · " + g.Rows.Count(r => r.Item.tier == "high") + " 高";
        }

        private void UpdateSelectionState()
        {
            List<CacheItem> selected = new List<CacheItem>();
            long bytes = 0;
            foreach (RowBinding r in _rows)
            {
                if (r.Box.Checked && r.Item.deletable)
                {
                    selected.Add(r.Item);
                    bytes += r.Item.sizeBytes;
                }
            }
            bool old = _syncing;
            _syncing = true;
            var highs = _rows.Where(r => r.Item.tier == "high" && r.Item.deletable).ToList();
            bool allHigh = highs.Count > 0 && highs.All(r => r.Box.Checked);
            _selectHigh.Checked = allHigh;
            _syncing = old;
            _cleanStatus.Text = selected.Count > 0
                ? "已选择 " + selected.Count + " 项 · 约 " + Fmt.Bytes(bytes) + "；点击清理后仍需确认。"
                : (_scanning ? "正在扫描…" : "尚未选择可清理项。高置信度默认选中，中置信度需手动勾选。");
            UpdateButtons();
        }

        private void UpdateButtons()
        {
            if (_cleanButton == null) return;
            _cleanButton.Enabled = !_scanning && !_deleting && _rows.Any(r => r.Box.Checked && r.Item.deletable);
            _refreshButton.Enabled = !_scanning && !_deleting;
            _selectHigh.Enabled = !_scanning && !_deleting && _rows.Any(r => r.Item.tier == "high" && r.Item.deletable);
        }

        private void RelayoutGroups()
        {
            if (_listPanel == null) return;
            int w = Math.Max(360, _listPanel.ClientSize.Width - 22);
            foreach (AppGroup g in _groups)
            {
                g.Card.Width = w;
                g.TotalLabel.Location = new Point(Math.Max(120, w - g.TotalLabel.Width - 16), 9);
                if (g.Chevron != null) g.Chevron.Location = new Point(Math.Max(100, g.TotalLabel.Left - 48), 9);
                if (g.NameLabel != null && g.Chevron != null) g.NameLabel.Width = Math.Max(70, g.Chevron.Left - 50);
                foreach (RowBinding r in g.Rows)
                {
                    r.Row.Width = w - 16;
                    r.PathLabel.Width = Math.Max(70, r.Row.Width - 36 - 184);
                    r.SizeLabel.Location = new Point(Math.Max(100, r.Row.Width - 146), 5);
                    r.TierLabel.Location = new Point(Math.Max(50, r.Row.Width - 58), 11);
                }
            }
            LayoutGroupPositions();
            UpdateScrollBar();
        }

        private void LayoutGroupPositions()
        {
            if (_listPanel == null) return;
            int y = 0;
            foreach (AppGroup g in _groups)
            {
                g.Card.Left = 0;
                g.Card.Top = y - _scrollValue;
                y += g.Card.Height + g.Card.Margin.Bottom;
            }
        }

        private void ScrollTo(int value)
        {
            int content = 0;
            foreach (AppGroup g in _groups) content += g.Card.Height + g.Card.Margin.Bottom;
            int viewport = Math.Max(1, _listPanel == null ? 1 : _listPanel.ClientSize.Height);
            int max = Math.Max(0, content - viewport);
            int nv = Math.Max(0, Math.Min(max, value));
            _scrollValue = nv;
            LayoutGroupPositions();
            UpdateScrollBar();
        }

        public bool PreFilterMessage(ref Message m)
        {
            if (m.Msg == 0x020A && _listHost != null && _listHost.Visible && _listHost.IsHandleCreated)
            {
                Point p = Control.MousePosition;
                Rectangle r = _listHost.RectangleToScreen(_listHost.ClientRectangle);
                if (r.Contains(p))
                {
                    int delta = (short)((long)m.WParam.ToInt64() >> 16);
                    if (delta != 0)
                    {
                        ScrollTo(_scrollValue - Math.Sign(delta) * 96);
                        return true;
                    }
                }
            }
            return false;
        }

        private void PositionListScroll()
        {
            if (_listHost == null || _listScroll == null) return;
            _listScroll.Bounds = new Rectangle(Math.Max(0, _listHost.ClientSize.Width - 16), 0, 16, Math.Max(1, _listHost.ClientSize.Height));
            _listScroll.BringToFront();
        }

        private void UpdateScrollBar()
        {
            if (_listPanel == null || _listScroll == null) return;
            int content = 0;
            foreach (AppGroup g in _groups) content += g.Card.Height + g.Card.Margin.Bottom;
            int viewport = Math.Max(1, _listPanel.ClientSize.Height);
            int max = Math.Max(0, content - viewport);
            int current = Math.Max(0, Math.Min(max, _scrollValue));
            bool old = _syncingScroll;
            _syncingScroll = true;
            try
            {
                _listScroll.SetRange(content, viewport);
                _listScroll.SetValueSilent(current);
                _listScroll.Visible = max > 0;
                if (_listScroll.Visible) _listScroll.BringToFront();
            }
            finally { _syncingScroll = old; }
        }

        private async Task CleanSelected()
        {
            if (_scanning || _deleting) return;
            List<CacheItem> selected = _rows.Where(r => r.Box.Checked && r.Item.deletable).Select(r => r.Item).ToList();
            if (selected.Count == 0) return;
            long bytes = selected.Sum(i => i.sizeBytes);
            string msg = "将删除 " + selected.Count + " 个缓存目录（约 " + Fmt.Bytes(bytes) + "）。\r\n\r\n" +
                "只清理规则命中的缓存内容，不会删除聊天记录、草稿、存档、登录态、Office 文档或源码；\r\n" +
                "运行中的软件会被跳过；清理后不可恢复。\r\n\r\n确认清理？";
            DialogResult answer = MessageBox.Show(this, msg, "确认清理", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            List<string> keys = selected.Select(i => i.key).ToList();
            string selFile = Path.Combine(PsBridge.WorkDir, "selection-" + Guid.NewGuid().ToString("N") + ".json");
            JavaScriptSerializer ser = new JavaScriptSerializer();
            File.WriteAllText(selFile, ser.Serialize(new Dictionary<string, object> { { "keys", keys } }), new UTF8Encoding(false));
            _deleting = true;
            _refreshButton.Enabled = false;
            _cleanButton.Enabled = false;
            _selectHigh.Enabled = false;
            _cleanStatus.Text = "正在清理所选缓存…";
            string error = null;
            DeleteResult res = null;
            try
            {
                string json = await Task.Run(() => PsBridge.Invoke("delete", selFile));
                ser.MaxJsonLength = 8 * 1024 * 1024;
                res = ser.Deserialize<DeleteResult>(json);
                if (res == null) error = "清理返回为空";
                else if (!res.ok) error = res.error ?? "清理失败";
            }
            catch (Exception ex) { error = ex.Message; }
            _deleting = false;
            try { File.Delete(selFile); } catch { }
            if (IsDisposed) return;
            if (error != null)
            {
                _cleanStatus.Text = "清理失败";
                MessageBox.Show(this, "清理失败：\n" + error, "ClearC", MessageBoxButtons.OK, MessageBoxIcon.Error);
                UpdateButtons();
                return;
            }
            StringBuilder sb = new StringBuilder();
            sb.AppendLine("清理完成：删除 " + res.deletedFiles + " 个文件 / " + Fmt.Bytes(res.deletedBytes) + "。");
            if (res.errors > 0) sb.AppendLine("错误：" + res.errors + " 项。");
            if (res.notes != null && res.notes.Length > 0)
            {
                sb.AppendLine("");
                int n = 0;
                foreach (string note in res.notes)
                {
                    if (n >= 4) break;
                    sb.AppendLine("• " + note);
                    n++;
                }
            }
            _lastLog = sb.ToString() + "\r\n时间：" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
            MessageBox.Show(this, sb.ToString(), "清理结果", MessageBoxButtons.OK, MessageBoxIcon.Information);
            await StartScan();
        }

        private void ShowRulesInfo()
        {
            if (_current == null || _current.db == null)
            {
                MessageBox.Show(this, "尚未完成扫描，暂无规则库信息。", "规则库", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            string s = "规则库版本：" + _current.db.version + "\r\n" +
                "发布日期：" + _current.db.publishedAt + "\r\n" +
                "Schema：v" + _current.db.schemaVersion + "\r\n" +
                "软件家族：" + _current.db.apps + " 个\r\n" +
                "缓存规则：" + _current.db.rules + " 条\r\n\r\n" +
                "当前为本地内置规则库；联网更新与签名校验在下一阶段接入。\r\n" +
                "算法完全离线，不上传扫描结果。";
            MessageBox.Show(this, s, "规则库", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        private void ShowLog()
        {
            MessageBox.Show(this, _lastLog, "清理日志", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        private void ShowSettings()
        {
            string s = "ClearC " + _version + " · GUI 预览版\r\n\r\n" +
                "规则库更新：未接入（当前仅使用内置规则库）。\r\n" +
                "算法：本地离线运行。\r\n" +
                "网络：本预览版不发起任何网络请求，无遥测。\r\n\r\n" +
                "下一阶段：签名规则库、默认开启且可关闭的更新、过期规则降级。";
            MessageBox.Show(this, s, "设置", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        [DllImport("user32.dll")]
        private static extern bool ShowScrollBar(IntPtr hWnd, int wBar, bool bShow);
        [DllImport("user32.dll")]
        private static extern bool ReleaseCapture();
        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, int Msg, IntPtr wParam, IntPtr lParam);
    }

    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            try
            {
                PsBridge.Init();
            }
            catch (Exception ex)
            {
                MessageBox.Show("ClearC 无法初始化：\n" + ex.Message, "ClearC", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            try
            {
                Application.Run(new MainForm());
            }
            finally
            {
                PsBridge.Cleanup();
            }
        }
    }
}
