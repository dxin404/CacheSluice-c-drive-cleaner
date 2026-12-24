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

namespace CacheSluiceGui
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
        public string category { get; set; }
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
        public double aiScore { get; set; }
        public string aiHint { get; set; }
        public string aiReason { get; set; }
        public string aiModel { get; set; }
        // Experimental (Beta) KB content-CNN evidence - advisory only.
        public string contentClass { get; set; }
        public string contentSafety { get; set; }
        public string contentHint { get; set; }
        public double contentScore { get; set; }
        public string contentReason { get; set; }
        public string contentModelVersion { get; set; }
        public int contentFilesAnalyzed { get; set; }
        public bool contentVeto { get; set; }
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

    internal class CompressionItem
    {
        public string key { get; set; }
        public string path { get; set; }
        public string appName { get; set; }
        public string tier { get; set; }
        public string status { get; set; }
        public string message { get; set; }
        public int compressedFiles { get; set; }
        public int decompressedFiles { get; set; }
        public int rolledBackFiles { get; set; }
        public int skippedFiles { get; set; }
        public int errors { get; set; }
        public long savedBytes { get; set; }
        public long releasedBytes { get; set; }
    }

    internal class CompressionResult
    {
        public bool ok { get; set; }
        public string error { get; set; }
        public string operation { get; set; }
        public bool applied { get; set; }
        public int selected { get; set; }
        public List<CompressionItem> items { get; set; }
        public string[] notes { get; set; }
        public string journalFile { get; set; }
        public int compressedFiles { get; set; }
        public int decompressedFiles { get; set; }
        public int rolledBackFiles { get; set; }
        public int skippedFiles { get; set; }
        public int errors { get; set; }
        public long totalSavedBytes { get; set; }
        public long totalReleasedBytes { get; set; }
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
                    string d = Path.Combine(b, "CacheSluice-Gui-" + Guid.NewGuid().ToString("N"));
                    Directory.CreateDirectory(Path.Combine(d, "config"));
                    _workDir = d;
                    break;
                }
                catch (Exception ex) { last = ex; }
            }
            if (_workDir == null) throw new Exception("no writable work directory" + (last != null ? ": " + last.Message : ""));
            File.WriteAllText(Path.Combine(_workDir, "config", "app-rules.json"), ReadResource("app-rules.json"), new UTF8Encoding(false));
            try { File.WriteAllText(Path.Combine(_workDir, "config", "cache-classifier.json"), ReadResource("cache-classifier.json"), new UTF8Encoding(false)); } catch { }
            try { File.WriteAllText(Path.Combine(_workDir, "config", "cache-content-cnn.json"), ReadResource("cache-content-cnn.json"), new UTF8Encoding(false)); } catch { }
            _script = ReadResource("CacheSluiceGui.ps1");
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

    internal class BufferedPanel : Panel
    {
        public BufferedPanel()
        {
            DoubleBuffered = true;
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
        }
    }

    internal class BufferedTable : TableLayoutPanel
    {
        public BufferedTable()
        {
            DoubleBuffered = true;
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
        }
    }

    internal class BufferedFlow : FlowLayoutPanel
    {
        public BufferedFlow()
        {
            DoubleBuffered = true;
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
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
        protected override bool ShowFocusCues { get { return false; } }
        protected override void OnClick(EventArgs e)
        {
            base.OnClick(e);
            Form f = FindForm();
            if (f != null) f.ActiveControl = null;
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
            float s = Math.Min(Width, Height) / 64f;
            Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (GraphicsPath p = RoundedPanel.RoundRect(r, 14))
            using (LinearGradientBrush b = new LinearGradientBrush(r, Color.FromArgb(116, 30, 44), Color.FromArgb(48, 13, 20), 135f))
            {
                e.Graphics.FillPath(b, p);
                using (Pen pen = new Pen(Color.FromArgb(120, 255, 230, 225), 1.2f)) e.Graphics.DrawPath(pen, p);
            }
            Color cream = Color.FromArgb(247, 238, 234);
            using (Pen handle = new Pen(cream, 3.4f * s))
            {
                handle.StartCap = System.Drawing.Drawing2D.LineCap.Round;
                handle.EndCap = System.Drawing.Drawing2D.LineCap.Round;
                e.Graphics.DrawArc(handle, 24.2f * s, 8.2f * s, 15.6f * s, 11.2f * s, 188, 164);
            }
            using (GraphicsPath lid = RoundedPanel.RoundRect(new Rectangle((int)(10.5f * s), (int)(16.2f * s), (int)(43f * s), (int)(7.4f * s)), (int)(3.6f * s)))
            using (SolidBrush br = new SolidBrush(cream)) e.Graphics.FillPath(br, lid);
            using (GraphicsPath body = RoundedPanel.RoundRect(new Rectangle((int)(15.5f * s), (int)(24.5f * s), (int)(33f * s), (int)(29f * s)), (int)(4.2f * s)))
            using (SolidBrush br = new SolidBrush(cream)) e.Graphics.FillPath(br, body);
            using (Font f = new Font("Segoe UI", 21f * s, FontStyle.Bold, GraphicsUnit.Pixel))
            using (SolidBrush br = new SolidBrush(Color.FromArgb(74, 17, 27)))
            using (StringFormat sf = new StringFormat())
            {
                sf.Alignment = StringAlignment.Center;
                sf.LineAlignment = StringAlignment.Center;
                e.Graphics.DrawString("C", f, br, new RectangleF(15.5f * s, 25f * s, 33f * s, 29f * s), sf);
            }
        }
    }

    internal class IndeterminateBar : Control
    {
        private Timer _timer;
        private float _pos;
        public IndeterminateBar()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint | ControlStyles.SupportsTransparentBackColor, true);
            BackColor = Theme.Bg;
            Height = 10;
        }
        public void Start()
        {
            if (_timer == null)
            {
                _timer = new Timer();
                _timer.Interval = 16;
                _timer.Tick += delegate
                {
                    _pos += 0.022f;
                    if (_pos > 1.2f) _pos = -0.2f;
                    Invalidate();
                };
            }
            _pos = -0.2f;
            _timer.Start();
            Invalidate();
        }
        public void Stop()
        {
            if (_timer != null) _timer.Stop();
        }
        protected override void Dispose(bool disposing)
        {
            if (disposing && _timer != null) { _timer.Stop(); _timer.Dispose(); _timer = null; }
            base.Dispose(disposing);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            e.Graphics.Clear(BackColor);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle track = new Rectangle(0, 0, Math.Max(1, Width - 1), Math.Max(1, Height - 1));
            using (GraphicsPath tp = RoundedPanel.RoundRect(track, track.Height / 2))
            using (SolidBrush tb = new SolidBrush(Color.FromArgb(58, 38, 43)))
            {
                e.Graphics.FillPath(tb, tp);
                Region old = e.Graphics.Clip;
                e.Graphics.SetClip(tp, CombineMode.Intersect);
                int sw = Math.Max(40, (int)(Width * 0.32));
                int x = (int)(-sw + (Width + sw) * _pos);
                Rectangle seg = new Rectangle(x, track.Y, sw, track.Height);
                using (GraphicsPath sp = RoundedPanel.RoundRect(seg, track.Height / 2))
                using (LinearGradientBrush sb = new LinearGradientBrush(seg, Color.FromArgb(226, 60, 60), Color.FromArgb(255, 128, 128), 0f))
                {
                    e.Graphics.FillPath(sb, sp);
                }
                e.Graphics.Clip = old;
            }
        }
    }

    internal class RoundCheckBox : Control
    {
        private CheckState _state = CheckState.Unchecked;
        private bool _hover;
        public bool ThreeState { get; set; }
        public event EventHandler CheckedChanged;

        public RoundCheckBox()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint | ControlStyles.SupportsTransparentBackColor, true);
            Size = new Size(22, 22);
            TabStop = false;
            BackColor = Theme.Card;
            Cursor = Cursors.Hand;
        }

        public CheckState CheckState
        {
            get { return _state; }
            set
            {
                if (_state == value) return;
                _state = value;
                Invalidate();
                EventHandler h = CheckedChanged;
                if (h != null) h(this, EventArgs.Empty);
            }
        }

        public bool Checked
        {
            get { return _state == CheckState.Checked; }
            set { CheckState = value ? CheckState.Checked : CheckState.Unchecked; }
        }

        protected override void OnEnabledChanged(EventArgs e)
        {
            base.OnEnabledChanged(e);
            Cursor = Enabled ? Cursors.Hand : Cursors.Default;
            Invalidate();
        }
        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnClick(EventArgs e)
        {
            base.OnClick(e);
            if (!Enabled) return;
            if (ThreeState)
            {
                if (_state == CheckState.Unchecked) CheckState = CheckState.Checked;
                else if (_state == CheckState.Checked) CheckState = CheckState.Indeterminate;
                else CheckState = CheckState.Unchecked;
            }
            else
            {
                CheckState = (_state == CheckState.Checked) ? CheckState.Unchecked : CheckState.Checked;
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            e.Graphics.Clear(BackColor);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle box = new Rectangle(2, 2, Math.Max(10, Width - 4), Math.Max(10, Height - 4));
            bool on = _state != CheckState.Unchecked;
            Color fill;
            Color border;
            if (!Enabled)
            {
                fill = on ? Color.FromArgb(198, 188, 190) : Color.FromArgb(38, 25, 28);
                border = Color.FromArgb(86, 66, 71);
            }
            else if (on)
            {
                fill = Color.White;
                border = Color.White;
            }
            else
            {
                fill = Color.FromArgb(40, 26, 29);
                border = _hover ? Theme.Text : Color.FromArgb(142, 112, 118);
            }
            using (GraphicsPath path = RoundedPanel.RoundRect(box, 7))
            using (SolidBrush b = new SolidBrush(fill))
            using (Pen pen = new Pen(border, 1.4f))
            {
                e.Graphics.FillPath(b, path);
                e.Graphics.DrawPath(pen, path);
            }
            if (!on) return;
            Color mark = Enabled ? Color.FromArgb(20, 13, 15) : Color.FromArgb(70, 56, 60);
            using (Pen pen = new Pen(mark, 2.2f))
            {
                pen.StartCap = LineCap.Round;
                pen.EndCap = LineCap.Round;
                pen.LineJoin = LineJoin.Round;
                if (_state == CheckState.Indeterminate)
                {
                    e.Graphics.DrawLine(pen, box.Left + 6, box.Top + box.Height / 2f, box.Right - 6, box.Top + box.Height / 2f);
                }
                else
                {
                    float x0 = box.Left + box.Width * 0.22f;
                    float y0 = box.Top + box.Height * 0.52f;
                    float x1 = box.Left + box.Width * 0.43f;
                    float y1 = box.Top + box.Height * 0.72f;
                    float x2 = box.Left + box.Width * 0.80f;
                    float y2 = box.Top + box.Height * 0.30f;
                    e.Graphics.DrawLines(pen, new PointF[] { new PointF(x0, y0), new PointF(x1, y1), new PointF(x2, y2) });
                }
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
            if (Viewport == vp && Maximum == max && Value <= max) return;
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
        public RoundCheckBox Box;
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
        public RoundCheckBox HeaderCheck;
        public Label TotalLabel;
        public List<RowBinding> Rows = new List<RowBinding>();
        public string AppId;
        public string AppName;
        public Label Chevron;
        public Label NameLabel;
        public bool Expanded = true;
    }

    internal class InfoBlock
    {
        public string Heading;
        public string Body;
        public InfoBlock(string heading, string body) { Heading = heading; Body = body; }
    }

    internal class MainForm : Form, IMessageFilter
    {
        private const string AppVersion = "1.3.2";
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
        private Label _selectedBig;
        private Label _selectedSub;
        private bool _showCleanResult;
        private string _cleanResultText = "";
        private System.Diagnostics.Stopwatch _progressWatch;
        private Panel _scanOverlay;
        private IndeterminateBar _scanBar;
        private Label _scanTitle;
        private Label _scanHint;
        private Label _scanElapsed;
        private Timer _scanTimer;
        private int _scanSeconds;
        private Panel _resizeHint;
        private bool _layoutQueued;
        private RoundButton _cleanButton;
        private RoundButton _refreshButton;
        private RoundCheckBox _selectHigh;
        private Label _selectHighLabel;
        private Panel _header;
        private Panel _cachePage;
        private Panel _infoPage;
        private Panel _infoBody;
        private Label _infoTitle;
        private Label _infoSub;
        private bool _infoNeedRender = true;
        private RoundButton _navCache;
        private RoundButton _navRules;
        private RoundButton _navLog;
        private RoundButton _navSettings;
        private List<InfoBlock> _infoBlocks = new List<InfoBlock>();
        private ScanResult _current;
        private bool _scanning;
        private bool _deleting;
        private bool _syncing;
        private string _lastLog = "暂无清理记录。";
        // Experimental (Beta) features: BOTH default to OFF on every launch.
        private bool _experimentalCompressEnabled;
        private bool _experimentalContentEnabled;
        private bool _experimentalBusy;
        private RoundCheckBox _expCompressCheck;
        private RoundCheckBox _expContentCheck;
        private Label _expCompressLabel;
        private Label _expContentLabel;
        private Label _expStatus;
        private RoundButton _compressButton;
        private RoundButton _decompressButton;
        private ToolTip _rowTip;

        public MainForm()
        {
            Text = "CacheSluice";
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            ClientSize = new Size(1120, 720);
            MinimumSize = new Size(1000, 600);
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.None;
            BackColor = Color.FromArgb(18, 11, 13);
            ForeColor = Theme.Text;
            Font = new Font("Microsoft YaHei UI", 9f);
            Padding = new Padding(6);
            TopMost = false;
            AutoScaleMode = AutoScaleMode.None;
            DoubleBuffered = true;
            KeyPreview = true;
            BuildUi();
            Shown += delegate { StartScan(); };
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
            TableLayoutPanel root = new BufferedTable();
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

            Panel content = new BufferedPanel();
            content.Dock = DockStyle.Fill;
            content.BackColor = Theme.Bg;
            content.Padding = new Padding(8, 6, 8, 8);
            root.Controls.Add(content, 0, 1);

            TableLayoutPanel grid = new BufferedTable();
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
            _cachePage = new BufferedPanel();
            _cachePage.Dock = DockStyle.Fill;
            _cachePage.BackColor = Theme.Bg;
            _cachePage.Margin = new Padding(0);
            _cachePage.Controls.Add(grid);
            content.Controls.Add(_cachePage);

            grid.Controls.Add(BuildSidebar(), 0, 0);
            grid.Controls.Add(BuildMiddle(), 1, 0);
            grid.Controls.Add(BuildRight(), 2, 0);
            BuildInfoPage(content);
        }

        private Panel BuildTitleBar()
        {
            Panel bar = new Panel();
            bar.Dock = DockStyle.Fill;
            bar.BackColor = Theme.Sidebar;
            bar.Margin = new Padding(0);
            Label title = MakeLabel("CacheSluice", 10.5f, Theme.Text, true);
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

            Label title = MakeLabel("CacheSluice", 12.5f, Theme.Text, true);
            title.Margin = new Padding(2, 0, 0, 2);
            nav.Controls.Add(title);
            Label sub = MakeLabel("C 盘缓存清理", 8.5f, Theme.Muted, false);
            sub.Margin = new Padding(3, 0, 0, 2);
            nav.Controls.Add(sub);
            Label ver = MakeLabel("Ver." + _version + " · 预览版", 8f, Theme.Muted, false);
            ver.Margin = new Padding(3, 0, 0, 16);
            nav.Controls.Add(ver);

            _navCache = MakeNav("▦  缓存扫描", false, delegate { ShowCachePage(); });
            _navRules = MakeNav("▤  规则库", false, (s, e) => ShowRulesInfo());
            _navLog = MakeNav("☰  清理日志", false, (s, e) => ShowLog());
            _navSettings = MakeNav("⚙  设置", false, (s, e) => ShowSettings());
            nav.Controls.Add(_navCache);
            nav.Controls.Add(_navRules);
            nav.Controls.Add(_navLog);
            nav.Controls.Add(_navSettings);
            Panel spacer = new Panel();
            spacer.Size = new Size(10, 14);
            spacer.Margin = new Padding(0, 0, 0, 8);
            spacer.BackColor = Theme.Sidebar;
            nav.Controls.Add(spacer);
            nav.Controls.Add(MakeNav("⏻  退出", false, delegate { Close(); }));
            UpdateNav(_navCache);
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

        private void UpdateNav(RoundButton active)
        {
            RoundButton[] navs = new RoundButton[] { _navCache, _navRules, _navLog, _navSettings };
            foreach (RoundButton b in navs)
            {
                if (b == null) continue;
                bool sel = ReferenceEquals(b, active);
                b.BackColor = sel ? Theme.AccentSoft : Theme.Sidebar;
                b.ForeColor = sel ? Color.White : Theme.Text;
                b.Font = new Font("Microsoft YaHei UI", 9.5f, sel ? FontStyle.Bold : FontStyle.Regular);
            }
        }

        private void ShowCachePage()
        {
            if (_cachePage == null || _infoPage == null) return;
            _infoPage.Visible = false;
            _cachePage.Visible = true;
            UpdateNav(_navCache);
        }

        private void BuildInfoPage(Panel host)
        {
            _infoPage = new BufferedPanel();
            _infoPage.Dock = DockStyle.None;
            _infoPage.BackColor = Theme.Bg;
            _infoPage.Margin = new Padding(0);
            _infoPage.Visible = false;
            _infoTitle = MakeLabel("", 15f, Theme.Text, true);
            _infoTitle.AutoSize = false;
            _infoTitle.Size = new Size(600, 36);
            _infoTitle.TextAlign = ContentAlignment.MiddleLeft;
            _infoTitle.Location = new Point(2, 0);
            _infoPage.Controls.Add(_infoTitle);
            _infoSub = MakeLabel("", 8.2f, Theme.Muted, false);
            _infoSub.Location = new Point(3, 40);
            _infoPage.Controls.Add(_infoSub);
            _infoBody = new Panel();
            _infoBody.BackColor = Theme.Bg;
            _infoBody.Location = new Point(0, 66);
            _infoBody.AutoScroll = true;
            _infoPage.Controls.Add(_infoBody);
            _infoPage.Resize += delegate { RelayoutInfoPage(); };
            host.Controls.Add(_infoPage);
            host.Resize += delegate { PositionInfoPage(); };
            PositionInfoPage();
        }

        private void PositionInfoPage()
        {
            if (_infoPage == null) return;
            Control host = _infoPage.Parent;
            if (host == null) return;
            int left = 208;
            int top = 6;
            _infoPage.Bounds = new Rectangle(left, top, Math.Max(200, host.ClientSize.Width - left - 8), Math.Max(100, host.ClientSize.Height - top - 8));
        }

        private void RelayoutInfoPage()
        {
            if (_infoPage == null || _infoBody == null || !_infoPage.Visible) return;
            int newW = Math.Max(10, _infoPage.ClientSize.Width);
            int newH = Math.Max(10, _infoPage.ClientSize.Height - 72);
            if (_infoBody.Bounds.Width != newW || _infoBody.Bounds.Height != newH)
                _infoBody.Bounds = new Rectangle(0, 72, newW, newH);
            if (_infoNeedRender || _infoBody.Controls.Count == 0)
            {
                RenderInfo();
            }
            else
            {
                LayoutInfoCards();
            }
        }

        private void ShowInfoPage(string title, string sub, List<InfoBlock> blocks, RoundButton nav)
        {
            _infoTitle.Text = title;
            _infoSub.Text = sub;
            _infoBlocks = blocks ?? new List<InfoBlock>();
            _infoNeedRender = true;
            try { _infoBody.AutoScrollPosition = new Point(0, 0); } catch { }
            _infoPage.Visible = true;
            _cachePage.Visible = true;
            PositionInfoPage();
            _infoPage.BringToFront();
            UpdateNav(nav);
            RelayoutInfoPage();
        }

        private void ClearControlsSafe(Control parent)
        {
            if (parent == null) return;
            Control[] old = new Control[parent.Controls.Count];
            parent.Controls.CopyTo(old, 0);
            for (int i = 0; i < old.Length; i++) old[i].Dispose();
            parent.Controls.Clear();
        }

        private void LayoutInfoCards()
        {
            if (_infoBody == null) return;
            _infoBody.SuspendLayout();
            try
            {
                // Reserve the vertical scrollbar width so the scrollbar appearing
                // never shrinks the client width into a horizontal scrollbar.
                int w = Math.Max(320, _infoBody.ClientSize.Width - 22 - SystemInformation.VerticalScrollBarWidth);
                int y = 0;
                foreach (Control c in _infoBody.Controls)
                {
                    RoundedPanel card = c as RoundedPanel;
                    if (card == null || card.Controls.Count < 2) continue;
                    Label head = card.Controls[0] as Label;
                    Label body = card.Controls[1] as Label;
                    if (head == null || body == null) continue;
                    head.Size = new Size(Math.Max(100, w - 28), 24);
                    int bh = TextRenderer.MeasureText(body.Text, body.Font, new Size(Math.Max(100, w - 28), 4000), TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl).Height;
                    body.Size = new Size(Math.Max(100, w - 28), Math.Max(20, bh));
                    card.Width = w;
                    card.Height = 40 + body.Height + 16;
                    card.Location = new Point(0, y);
                    y += card.Height + 10;
                }
                _infoBody.AutoScrollMinSize = new Size(0, y);
            }
            finally { _infoBody.ResumeLayout(); }
        }

        private void RenderInfo()
        {
            if (_infoBody == null) return;
            ClearControlsSafe(_infoBody);
            int w = Math.Max(320, _infoBody.ClientSize.Width - 22 - SystemInformation.VerticalScrollBarWidth);
            foreach (InfoBlock b in _infoBlocks)
            {
                RoundedPanel card = new RoundedPanel();
                card.Width = w;
                card.BackColor = Theme.Card;
                card.BorderColor = Theme.Border;
                card.Radius = 16;
                card.Margin = new Padding(0);
                card.Padding = new Padding(0);
                Label head = MakeLabel(b.Heading, 10.5f, Theme.Text, true);
                head.AutoSize = false;
                head.Size = new Size(Math.Max(100, w - 28), 24);
                head.Location = new Point(14, 11);
                head.BackColor = Theme.Card;
                card.Controls.Add(head);
                Label body = MakeLabel(b.Body, 9f, Theme.Muted, false);
                body.AutoSize = false;
                body.BackColor = Theme.Card;
                body.Location = new Point(14, 40);
                card.Controls.Add(body);
                _infoBody.Controls.Add(card);
            }
            _infoNeedRender = false;
            LayoutInfoCards();
        }

        private Control BuildMiddle()
        {
            TableLayoutPanel mid = new BufferedTable();
            mid.Dock = DockStyle.Fill;
            mid.ColumnCount = 1;
            mid.RowCount = 3;
            mid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            mid.RowStyles.Add(new RowStyle(SizeType.Absolute, 64f));
            mid.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
            mid.RowStyles.Add(new RowStyle(SizeType.Absolute, 52f));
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
            _headerCount = MakeLabel("", 9f, Theme.Text, false);
            _headerCount.AutoSize = false;
            _headerCount.Size = new Size(140, 24);
            _headerCount.TextAlign = ContentAlignment.MiddleRight;
            _headerCount.Location = new Point(300, 6);
            _header.Controls.Add(_headerCount);
            _selectHigh = new RoundCheckBox();
            _selectHigh.BackColor = Theme.Bg;
            _selectHigh.Size = new Size(22, 22);
            _selectHigh.Enabled = false;
            _selectHigh.Location = new Point(300, 34);
            _selectHigh.CheckedChanged += delegate
            {
                if (_syncing) return;
                _showCleanResult = false;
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
            _selectHighLabel = MakeLabel("全选高置信度", 8.5f, Theme.Muted, false);
            _selectHighLabel.Cursor = Cursors.Hand;
            _selectHighLabel.Location = new Point(326, 34);
            _selectHighLabel.Click += delegate { if (_selectHigh.Enabled) _selectHigh.Checked = !_selectHigh.Checked; };
            _header.Controls.Add(_selectHighLabel);
            _toggleAll = MakeLabel("全部折叠", 8.5f, Theme.Muted, false);
            _toggleAll.Cursor = Cursors.Hand;
            _toggleAll.Location = new Point(200, 6);
            _toggleAll.Click += delegate { ToggleAllGroups(); };
            _header.Controls.Add(_toggleAll);
            _header.Resize += delegate
            {
                _headerCount.Location = new Point(Math.Max(180, _header.ClientSize.Width - 150), 6);
                _selectHigh.Location = new Point(Math.Max(160, _header.ClientSize.Width - 150), 34);
                if (_selectHighLabel != null) _selectHighLabel.Location = new Point(_selectHigh.Right + 6, 34);
                _toggleAll.Location = new Point(Math.Max(20, _header.ClientSize.Width - 270), 6);
            };
            mid.Controls.Add(_header, 0, 0);

            _listPanel = new BufferedPanel();
            _listPanel.Dock = DockStyle.Fill;
            _listPanel.BackColor = Theme.Bg;
            _listPanel.Margin = new Padding(0);
            _listPanel.Padding = new Padding(0);
            _listPanel.Resize += delegate { ScheduleRelayout(); };

            _listHost = new BufferedPanel();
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

            _scanOverlay = new BufferedPanel();
            _scanOverlay.BackColor = Theme.Bg;
            _scanOverlay.Visible = false;
            _scanTitle = MakeLabel("正在扫描软件缓存", 12f, Theme.Text, true);
            _scanOverlay.Controls.Add(_scanTitle);
            _scanBar = new IndeterminateBar();
            _scanBar.BackColor = Theme.Bg;
            _scanOverlay.Controls.Add(_scanBar);
            _scanHint = MakeLabel("正在读取软件清单、匹配规则并统计缓存大小…", 8.5f, Theme.Muted, false);
            _scanOverlay.Controls.Add(_scanHint);
            _scanElapsed = MakeLabel("已用时 0 秒", 8.5f, Theme.Muted, false);
            _scanOverlay.Controls.Add(_scanElapsed);
            _scanOverlay.Resize += delegate { LayoutScanOverlay(); };
            _listHost.Controls.Add(_scanOverlay);

            _resizeHint = new Panel();
            _resizeHint.Dock = DockStyle.Fill;
            _resizeHint.BackColor = Theme.Bg;
            _resizeHint.Visible = false;
            Label rh = MakeLabel("正在调整窗口大小…", 10f, Theme.Muted, false);
            _resizeHint.Controls.Add(rh);
            _resizeHint.Resize += delegate
            {
                rh.Location = new Point(Math.Max(0, (_resizeHint.ClientSize.Width - rh.Width) / 2), Math.Max(0, (_resizeHint.ClientSize.Height - rh.Height) / 2));
            };
            _listHost.Controls.Add(_resizeHint);

            mid.Controls.Add(_listHost, 0, 1);

            _lowLabel = MakeLabel("绿=高置信度（可放心清理）  黄=中置信度（需确认）", 8.2f, Theme.Muted, false);
            _lowLabel.Dock = DockStyle.Fill;
            _lowLabel.AutoSize = false;
            _lowLabel.TextAlign = ContentAlignment.MiddleLeft;
            _lowLabel.Margin = new Padding(2, 0, 0, 0);
            mid.Controls.Add(_lowLabel, 0, 2);

            return mid;
        }

        private Control BuildRight()
        {
            FlowLayoutPanel right = new BufferedFlow();
            right.Dock = DockStyle.Fill;
            right.FlowDirection = FlowDirection.TopDown;
            right.WrapContents = false;
            right.AutoScroll = true;
            right.BackColor = Theme.Bg;
            right.Padding = new Padding(0, 0, 2, 0);
            right.Margin = new Padding(0);

            RoundedPanel controlCard = MakeCard("清理控制", 206);
            _cleanButton = new RoundButton();
            _cleanButton.Text = "清理所选";
            _cleanButton.Location = new Point(14, 40);
            _cleanButton.Size = new Size(154, 44);
            _cleanButton.BackColor = Theme.Accent;
            _cleanButton.ForeColor = Color.White;
            _cleanButton.Font = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold);
            _cleanButton.FlatAppearance.MouseOverBackColor = Theme.AccentHover;
            _cleanButton.Enabled = false;
            _cleanButton.Click += async (s, e) => { try { await CleanSelected(); } catch (Exception ex) { ReportUiError("清理失败", ex); } };
            controlCard.Controls.Add(_cleanButton);

            _refreshButton = new RoundButton();
            _refreshButton.Text = "重新扫描";
            _refreshButton.Location = new Point(176, 40);
            _refreshButton.Size = new Size(94, 44);
            _refreshButton.BackColor = Theme.CardAlt;
            _refreshButton.ForeColor = Theme.Text;
            _refreshButton.Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold);
            _refreshButton.FlatAppearance.MouseOverBackColor = Color.FromArgb(80, 54, 60);
            _refreshButton.Click += async (s, e) => { try { _showCleanResult = false; await StartScan(); } catch (Exception ex) { ReportUiError("扫描失败", ex); } };
            controlCard.Controls.Add(_refreshButton);

            _selectedSub = MakeLabel("未选择", 8.5f, Theme.Muted, false);
            _selectedSub.AutoSize = false;
            _selectedSub.Size = new Size(256, 20);
            _selectedSub.Location = new Point(14, 88);
            _selectedSub.BackColor = Theme.Card;
            _selectedSub.TextAlign = ContentAlignment.MiddleLeft;
            controlCard.Controls.Add(_selectedSub);
            _selectedBig = MakeLabel("0 B", 18f, Theme.Text, true);
            _selectedBig.AutoSize = false;
            _selectedBig.Size = new Size(256, 46);
            _selectedBig.Location = new Point(14, 104);
            _selectedBig.BackColor = Theme.Card;
            _selectedBig.TextAlign = ContentAlignment.MiddleLeft;
            controlCard.Controls.Add(_selectedBig);
            _cleanStatus = MakeLabel("正在准备扫描…", 8.2f, Theme.Muted, false);
            _cleanStatus.AutoSize = false;
            _cleanStatus.Size = new Size(256, 50);
            _cleanStatus.Location = new Point(14, 150);
            _cleanStatus.BackColor = Theme.Card;
            _cleanStatus.TextAlign = ContentAlignment.MiddleLeft;
            controlCard.Controls.Add(_cleanStatus);
            right.Controls.Add(controlCard);

            RoundedPanel statsCard = MakeCard("扫描摘要", 252);
            AddStatRow(statsCard, 42, "software", "软件清单");
            AddStatRow(statsCard, 70, "high", "高置信度");
            AddStatRow(statsCard, 98, "medium", "中置信度");
            AddStatRow(statsCard, 126, "ignored", "已忽略低置信度");
            AddStatRow(statsCard, 154, "running", "运行中跳过");
            AddStatRow(statsCard, 182, "db", "规则库");
            _scanStatus = MakeLabel("上次扫描：—", 8f, Theme.Muted, false);
            _scanStatus.AutoSize = false;
            _scanStatus.Size = new Size(256, 40);
            _scanStatus.Location = new Point(14, 208);
            statsCard.Controls.Add(_scanStatus);
            right.Controls.Add(statsCard);

            right.Controls.Add(BuildExperimentalCard());
            return right;
        }

        // Experimental features (Beta) card. Always clearly marked, default OFF,
        // requires an explicit opt-in confirmation, and the actions require a
        // second confirmation dialog before touching any file attribute.
        private RoundedPanel BuildExperimentalCard()
        {
            RoundedPanel card = MakeCard("实验性功能（Beta）", 174);
            card.Margin = new Padding(0, 0, 0, 4);
            if (card.Controls.Count > 0)
            {
                Label title = card.Controls[0] as Label;
                if (title != null)
                {
                    title.Location = new Point(14, 3);
                    title.Font = new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold);
                    title.ForeColor = Theme.Amber;
                }
            }
            Label sub = MakeLabel("动态压缩（NTFS 透明压缩） / 内容识别", 6.8f, Theme.Muted, false);
            sub.Location = new Point(14, 28);
            card.Controls.Add(sub);

            Label risk = MakeLabel("默认关闭。可能影响兼容性/性能/数据；需二次确认，可解压回退。", 6.8f, Theme.Amber, false);
            risk.AutoSize = false;
            risk.Size = new Size(256, 40);
            risk.Location = new Point(14, 45);
            card.Controls.Add(risk);

            _expCompressCheck = new RoundCheckBox();
            _expCompressCheck.Size = new Size(16, 16);
            _expCompressCheck.Location = new Point(14, 88);
            _expCompressCheck.BackColor = Theme.Card;
            _expCompressCheck.Checked = false;
            _expCompressCheck.CheckedChanged += delegate { OnExperimentalCompressToggled(); };
            card.Controls.Add(_expCompressCheck);
            _expCompressLabel = MakeLabel("启用实验性动态压缩（Beta）", 7.2f, Theme.Text, false);
            _expCompressLabel.Location = new Point(35, 86);
            _expCompressLabel.Cursor = Cursors.Hand;
            _expCompressLabel.Click += delegate { if (_expCompressCheck.Enabled) _expCompressCheck.Checked = !_expCompressCheck.Checked; };
            card.Controls.Add(_expCompressLabel);

            _expContentCheck = new RoundCheckBox();
            _expContentCheck.Size = new Size(16, 16);
            _expContentCheck.Location = new Point(14, 107);
            _expContentCheck.BackColor = Theme.Card;
            _expContentCheck.Checked = false;
            _expContentCheck.CheckedChanged += delegate { OnExperimentalContentToggled(); };
            card.Controls.Add(_expContentCheck);
            _expContentLabel = MakeLabel("启用实验性内容识别（Beta）", 7.2f, Theme.Text, false);
            _expContentLabel.Location = new Point(35, 105);
            _expContentLabel.Cursor = Cursors.Hand;
            _expContentLabel.Click += delegate { if (_expContentCheck.Enabled) _expContentCheck.Checked = !_expContentCheck.Checked; };
            card.Controls.Add(_expContentLabel);

            _compressButton = new RoundButton();
            _compressButton.Text = "压缩所选";
            _compressButton.Location = new Point(14, 125);
            _compressButton.Size = new Size(122, 26);
            _compressButton.BackColor = Theme.CardAlt;
            _compressButton.ForeColor = Theme.Text;
            _compressButton.Font = new Font("Microsoft YaHei UI", 7.4f, FontStyle.Bold);
            _compressButton.FlatAppearance.MouseOverBackColor = Color.FromArgb(80, 54, 60);
            _compressButton.Enabled = false;
            _compressButton.Click += async (s, e) => { try { await CompressSelected(); } catch (Exception ex) { ReportUiError("压缩失败（Beta）", ex); } };
            card.Controls.Add(_compressButton);

            _decompressButton = new RoundButton();
            _decompressButton.Text = "解压所选";
            _decompressButton.Location = new Point(146, 125);
            _decompressButton.Size = new Size(124, 26);
            _decompressButton.BackColor = Theme.CardAlt;
            _decompressButton.ForeColor = Theme.Text;
            _decompressButton.Font = new Font("Microsoft YaHei UI", 7.4f, FontStyle.Bold);
            _decompressButton.FlatAppearance.MouseOverBackColor = Color.FromArgb(80, 54, 60);
            _decompressButton.Enabled = false;
            _decompressButton.Click += async (s, e) => { try { await DecompressSelected(); } catch (Exception ex) { ReportUiError("解压失败（Beta）", ex); } };
            card.Controls.Add(_decompressButton);

            _expStatus = MakeLabel("实验性功能默认关闭（Beta）", 6.8f, Theme.Muted, false);
            _expStatus.AutoSize = false;
            _expStatus.AutoEllipsis = true;
            _expStatus.Size = new Size(256, 18);
            _expStatus.Location = new Point(14, 153);
            _expStatus.TextAlign = ContentAlignment.MiddleLeft;
            card.Controls.Add(_expStatus);
            return card;
        }

        private void UpdateExperimentalButtons()
        {
            bool busy = _scanning || _deleting || _experimentalBusy;
            bool anySelected = _rows.Any(r => r.Box.Checked && r.Item.deletable);
            if (_compressButton != null) _compressButton.Enabled = !busy && _experimentalCompressEnabled && anySelected;
            if (_decompressButton != null) _decompressButton.Enabled = !busy && _experimentalCompressEnabled && anySelected;
            if (_expCompressCheck != null) _expCompressCheck.Enabled = !busy;
            if (_expContentCheck != null) _expContentCheck.Enabled = !busy;
        }

        private void OnExperimentalCompressToggled()
        {
            if (_syncing) return;
            if (_scanning || _deleting || _experimentalBusy)
            {
                _syncing = true;
                _expCompressCheck.Checked = _experimentalCompressEnabled;
                _syncing = false;
                UpdateExperimentalButtons();
                return;
            }
            if (_expCompressCheck.Checked)
            {
                DialogResult ans = MessageBox.Show(this,
                    "实验性功能（Beta）— 动态压缩\r\n\r\n" +
                    "风险提示：\r\n" +
                    "• 本功能是实验性选项，默认关闭；NTFS 透明压缩可能影响个别程序的兼容性或性能。\r\n" +
                    "• 仅在你之后主动勾选缓存项、点击“压缩所选”并再次确认后，才修改所选缓存目录内普通文件的压缩属性；不会删除任何文件；\r\n" +
                    "• 会跳过 never 列表、受保护路径、用户数据/文档/存档、EFS/稀疏/已压缩/被占用文件；\r\n" +
                    "• 实测节省空间不足会自动回滚；可随时点击“解压所选”还原；\r\n" +
                    "• 数据、兼容性与误判风险由你自行承担。\r\n\r\n确认启用？",
                    "实验性功能（Beta）— 动态压缩", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
                if (ans != DialogResult.Yes)
                {
                    _syncing = true;
                    _expCompressCheck.Checked = false;
                    _syncing = false;
                    UpdateExperimentalButtons();
                    return;
                }
                _experimentalCompressEnabled = true;
                _expStatus.Text = "动态压缩已启用（Beta）：勾选后压缩并确认";
            }
            else
            {
                _experimentalCompressEnabled = false;
                _expStatus.Text = "动态压缩未启用（Beta）";
            }
            UpdateExperimentalButtons();
        }

        private async void OnExperimentalContentToggled()
        {
            try { await ToggleExperimentalContentAsync(); }
            catch (Exception ex) { ReportUiError("内容识别（Beta）失败", ex); }
        }

        private async Task ToggleExperimentalContentAsync()
        {
            if (_syncing) return;
            if (_scanning || _deleting || _experimentalBusy)
            {
                _syncing = true;
                _expContentCheck.Checked = _experimentalContentEnabled;
                _syncing = false;
                UpdateExperimentalButtons();
                return;
            }
            if (_expContentCheck.Checked)
            {
                DialogResult ans = MessageBox.Show(this,
                    "实验性功能（Beta）— 内容识别\r\n\r\n" +
                    "风险提示：\r\n" +
                    "• 本功能是实验性选项，默认关闭；内容模型基于合成数据训练，存在误判风险（可能把用户数据误判为缓存或反之）。\r\n" +
                    "• 结果仅作实验性建议（Beta）；高置信“用户数据”内容证据会否决该缓存项的自动可清理状态（降级为需确认/不可选）；\r\n" +
                    "• 仅在本机读取抽样内容（最多 4KB/文件、最多 12 个文件/候选），不联网、不上传、不写入日志；\r\n" +
                    "• 不会删除任何文件，也不绕过 never 列表/受保护路径/运行中跳过规则。\r\n\r\n启用后将重新扫描（只读），是否继续？",
                    "实验性功能（Beta）— 内容识别", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
                if (ans != DialogResult.Yes)
                {
                    _syncing = true;
                    _expContentCheck.Checked = false;
                    _syncing = false;
                    UpdateExperimentalButtons();
                    return;
                }
                _experimentalContentEnabled = true;
                _expStatus.Text = "内容识别（Beta，仅建议）扫描中…";
                UpdateExperimentalButtons();
                _showCleanResult = false;
                await StartScan();
            }
            else
            {
                _experimentalContentEnabled = false;
                _expStatus.Text = "内容识别未启用（Beta）";
                UpdateExperimentalButtons();
                _showCleanResult = false;
                await StartScan();
            }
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
            Label l = MakeLabel(label, 8.2f, Theme.Muted, false);
            l.AutoSize = false;
            l.Size = new Size(126, 22);
            l.Location = new Point(12, y);
            l.TextAlign = ContentAlignment.MiddleLeft;
            card.Controls.Add(l);
            Label v = MakeLabel("—", 8.2f, Theme.Text, false);
            v.AutoSize = false;
            v.Size = new Size(130, 22);
            v.Location = new Point(142, y);
            v.TextAlign = ContentAlignment.MiddleRight;
            card.Controls.Add(v);
            _statValues[key] = v;
        }

        private void UpdateExperimentalSummary(ScanResult res)
        {
            if (_expStatus == null) return;
            if (res == null || res.items == null)
            {
                if (!_experimentalContentEnabled && !_experimentalCompressEnabled)
                    _expStatus.Text = "实验性功能默认关闭（Beta）";
                UpdateExperimentalButtons();
                return;
            }
            if (_experimentalContentEnabled)
            {
                int analyzed = res.items.Count(i => !string.IsNullOrEmpty(i.contentModelVersion));
                int neutral = res.items.Count(i => string.IsNullOrEmpty(i.contentModelVersion) && !string.IsNullOrEmpty(i.contentReason));
                int vetoed = res.items.Count(i => i.contentVeto);
                if (analyzed > 0)
                    _expStatus.Text = "内容识别（Beta）：分析 " + analyzed + " 项，否决 " + vetoed + " 项" +
                        (_experimentalCompressEnabled ? " · 压缩开" : "");
                else
                    _expStatus.Text = "内容识别（Beta）：模型不可用，已中性降级 " + neutral + " 项";
            }
            else if (_experimentalCompressEnabled)
            {
                _expStatus.Text = "动态压缩已启用（Beta）：勾选后压缩并确认";
            }
            else
            {
                _expStatus.Text = "实验性功能默认关闭（Beta）";
            }
            UpdateExperimentalButtons();
        }

        private async Task CompressSelected()
        {
            if (_scanning || _deleting || _experimentalBusy) return;
            if (!_experimentalCompressEnabled)
            {
                _expStatus.Text = "动态压缩未启用（Beta）";
                return;
            }
            List<CacheItem> selected = _rows.Where(r => r.Box.Checked && r.Item.deletable).Select(r => r.Item).ToList();
            if (selected.Count == 0) return;
            long bytes = selected.Sum(i => i.sizeBytes);
            string msg = "实验性功能（Beta）— 动态压缩确认\r\n\r\n" +
                "将使用 NTFS 透明压缩处理已勾选的 " + selected.Count + " 个缓存目录（逻辑大小约 " + Fmt.Bytes(bytes) + "）。\r\n\r\n" +
                "• 不删除任何文件；仅修改普通缓存文件的 NTFS 压缩属性，应用仍可正常读写；\r\n" +
                "• 跳过 never 列表、受保护路径、用户数据/文档/存档、EFS/稀疏/已压缩/被占用文件；\r\n" +
                "• 实测节省空间不足会自动回滚；可点击“解压所选”还原；\r\n" +
                "• 实验性功能可能带来兼容性/性能/误判风险，请确认已了解并自行承担。\r\n\r\n确认压缩？";
            DialogResult answer = MessageBox.Show(this, msg, "实验性功能（Beta）— 压缩确认", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            await RunExperimentAction("compress", selected, "正在压缩所选缓存（实验性 Beta）", "正在执行 NTFS 透明压缩，不会删除文件…");
        }

        private async Task DecompressSelected()
        {
            if (_scanning || _deleting || _experimentalBusy) return;
            if (!_experimentalCompressEnabled)
            {
                _expStatus.Text = "动态压缩未启用（Beta）";
                return;
            }
            List<CacheItem> selected = _rows.Where(r => r.Box.Checked && r.Item.deletable).Select(r => r.Item).ToList();
            if (selected.Count == 0) return;
            string msg = "实验性功能（Beta）— 解压确认\r\n\r\n" +
                "将取消已勾选的 " + selected.Count + " 个缓存目录中已压缩文件的 NTFS 压缩属性（只处理已压缩文件）。\r\n\r\n" +
                "• 不会删除任何文件，仅还原压缩前的磁盘占用；\r\n" +
                "• 跳过 never 列表、受保护路径、用户数据/文档/存档、未压缩/被占用文件；\r\n" +
                "• 应用运行中会跳过对应目录，关闭后可重试。\r\n\r\n确认解压？";
            DialogResult answer = MessageBox.Show(this, msg, "实验性功能（Beta）— 解压确认", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            await RunExperimentAction("decompress", selected, "正在解压所选缓存（实验性 Beta）", "正在取消 NTFS 压缩属性，不会删除文件…");
        }

        private async Task RunExperimentAction(string action, List<CacheItem> selected, string title, string hint)
        {
            List<string> keys = selected.Select(i => i.key).ToList();
            bool enableContent = _experimentalContentEnabled;
            string selFile = Path.Combine(PsBridge.WorkDir, action + "-" + Guid.NewGuid().ToString("N") + ".json");
            JavaScriptSerializer ser = new JavaScriptSerializer();
            try { File.WriteAllText(selFile, ser.Serialize(new Dictionary<string, object> { { "keys", keys }, { "enableContent", enableContent } }), new UTF8Encoding(false)); }
            catch (Exception ex) { _expStatus.Text = "实验性操作失败（Beta）：" + ex.Message; return; }
            _experimentalBusy = true;
            _showCleanResult = false;
            UpdateButtons();
            UpdateExperimentalButtons();
            ShowProgress(title, hint);
            string error = null;
            CompressionResult res = null;
            try
            {
                string json = await Task.Run(() => PsBridge.Invoke(action, selFile));
                ser.MaxJsonLength = 16 * 1024 * 1024;
                res = ser.Deserialize<CompressionResult>(json);
                if (res == null) error = "操作返回为空";
                else if (!res.ok) error = res.error ?? "操作失败";
            }
            catch (Exception ex) { error = ex.Message; }
            finally
            {
                _experimentalBusy = false;
                HideProgress();
                try { File.Delete(selFile); } catch { }
            }
            if (IsDisposed) return;
            if (error != null)
            {
                _expStatus.Text = "实验性操作失败（Beta）：" + error;
                _lastLog = "实验性操作失败（Beta）：" + error + "\r\n时间：" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
                UpdateButtons();
                UpdateExperimentalButtons();
                return;
            }
            string summary;
            StringBuilder log = new StringBuilder();
            if (action == "compress")
            {
                if (res.totalSavedBytes > 0)
                {
                    summary = "已压缩 " + res.compressedFiles + " 个文件，节省 " + Fmt.Bytes(res.totalSavedBytes) + "（Beta）";
                    if (res.rolledBackFiles > 0) summary += " · 回滚" + res.rolledBackFiles;
                    if (res.errors > 0) summary += " · 错" + res.errors;
                }
                else if (res.rolledBackFiles > 0)
                {
                    summary = "收益不足，已回滚 " + res.rolledBackFiles + " 个文件（Beta）";
                }
                else
                {
                    summary = "未压缩（Beta）· 跳过" + res.skippedFiles + " · 错误" + res.errors;
                }
                log.AppendLine("实验性功能（Beta）— 动态压缩：" + summary);
                log.AppendLine("操作日志（journal）：" + (res.journalFile ?? ""));
            }
            else
            {
                if (res.decompressedFiles > 0)
                {
                    summary = "已解压 " + res.decompressedFiles + " 个文件，恢复 " + Fmt.Bytes(res.totalReleasedBytes) + "（Beta）" +
                        (res.errors > 0 ? " · 错" + res.errors : "");
                }
                else
                {
                    summary = "未解压（Beta）· 跳过" + res.skippedFiles + " · 错误" + res.errors;
                }
                log.AppendLine("实验性功能（Beta）— 解压：" + summary);
                log.AppendLine("操作日志（journal）：" + (res.journalFile ?? ""));
            }
            if (res.notes != null)
            {
                int n = 0;
                foreach (string note in res.notes)
                {
                    if (n >= 6) break;
                    log.AppendLine("• " + note);
                    n++;
                }
            }
            _lastLog = log.ToString() + "\r\n时间：" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
            _expStatus.Text = summary;
            UpdateButtons();
            UpdateExperimentalButtons();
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
            _lowLabel.Text = "绿=高置信度（可放心清理）  黄=中置信度（需确认）\n已忽略 " + res.stats.ignoredLowApps + " 个低置信度应用" +
                (res.stats.genericCount > 0 ? " · 通用匹配 " + res.stats.genericCount + " 项（中置信度）" : "") +
                (res.stats.truncated ? " · 已截断" : "");
            _scanStatus.Text = "上次扫描：" + (res.scannedAt ?? "—") + "\n耗时 " + res.stats.durationMs + " ms" +
                (res.stats.matchedApps > 0 ? " · 匹配 " + res.stats.matchedApps + " 个软件家族" : "");
        }

        private async Task StartScan()
        {
            if (_scanning || _deleting || _experimentalBusy) return;
            _scanning = true;
            if (!_showCleanResult) { UpdateSelectedDisplay(0, 0); }
            ShowScanProgress();
            _refreshButton.Enabled = false;
            _cleanButton.Enabled = false;
            _selectHigh.Enabled = false;
            UpdateExperimentalButtons();
            _cleanStatus.Text = "正在读取软件清单与规则候选…";
            _lowLabel.Text = "绿=高置信度（可放心清理）  黄=中置信度（需确认）\n正在扫描（只读，不会删除任何文件）…";
            _headerCount.Text = "";
            _syncing = true;
            _selectHigh.Checked = false;
            _syncing = false;
            ClearGroups();
            string error = null;
            ScanResult res = null;
            string optionsFile = Path.Combine(PsBridge.WorkDir, "scan-options-" + Guid.NewGuid().ToString("N") + ".json");
            try
            {
                File.WriteAllText(optionsFile,
                    "{\"enableContent\":" + (_experimentalContentEnabled ? "true" : "false") + "}",
                    new UTF8Encoding(false));
            }
            catch { optionsFile = null; }
            try
            {
                string optForCall = optionsFile;
                string json = await Task.Run(() => PsBridge.Invoke("scan", optForCall));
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
            finally
            {
                try { if (!string.IsNullOrEmpty(optionsFile)) File.Delete(optionsFile); } catch { }
            }
            _scanning = false;
            HideScanProgress();
            _refreshButton.Enabled = true;
            if (IsDisposed) return;
            if (error != null)
            {
                HideScanProgress();
                _cleanStatus.Text = "扫描失败";
                _lowLabel.Text = "扫描失败：" + error;
                if (_expStatus != null)
                {
                    _expStatus.Text = (_experimentalContentEnabled || _experimentalCompressEnabled)
                        ? "实验性功能（Beta）扫描失败：" + error
                        : "扫描失败";
                }
                UpdateButtons();
                UpdateExperimentalButtons();
                MessageBox.Show(this, "扫描失败：\n" + error, "CacheSluice", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            _current = res;
            Populate(res);
            UpdateStats(res);
            UpdateExperimentalSummary(res);
            if (_showCleanResult)
            {
                _cleanStatus.Text = _cleanResultText;
            }
            else
            {
                bool anySelected = _rows.Any(r => r.Box.Checked && r.Item.deletable);
                _cleanStatus.Text = res.stats.highCount > 0
                    ? (anySelected ? "点击清理后仍需确认" : "高置信度项已默认选中；中置信度需手动勾选。")
                    : "未发现高置信度项；可展开中置信度后手动选择。";
            }
            UpdateButtons();
        }

        private void ClearGroups()
        {
            _syncing = true;
            _groups.Clear();
            _rows.Clear();
            if (_rowTip != null) { try { _rowTip.Dispose(); } catch { } _rowTip = null; }
            if (_listPanel != null) ClearControlsSafe(_listPanel);
            _syncing = false;
        }

        private void Populate(ScanResult res)
        {
            ClearGroups();
            List<CacheItem> items = res.items ?? new List<CacheItem>();
            var grouped = items.GroupBy(x => x.ruleId == "generic" ? "generic" : (x.appId ?? x.appName ?? "unknown"))
                .Select(g => new { Key = g.Key, Items = g.ToList(), Name = g.Key == "generic" ? "通用匹配（中置信度）" : (((g.First().category ?? "") == "game") ? "游戏 · " + (g.First().appName ?? g.Key) : (g.First().appName ?? g.Key)) })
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

            g.HeaderCheck = new RoundCheckBox();
            g.HeaderCheck.ThreeState = true;
            g.HeaderCheck.Size = new Size(22, 22);
            g.HeaderCheck.Location = new Point(13, 10);
            g.HeaderCheck.BackColor = Theme.Card;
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

            g.TotalLabel = MakeLabel("", 8.5f, Theme.Text, true);
            g.TotalLabel.AutoSize = false;
            g.TotalLabel.Size = new Size(190, 24);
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

                RoundCheckBox cb = new RoundCheckBox();
                cb.Size = new Size(22, 22);
                cb.Location = new Point(8, 9);
                cb.BackColor = Theme.Card;
                cb.Enabled = item.deletable || item.running;
                row.Controls.Add(cb);

                string rowName = (item.label ?? item.ruleId ?? "缓存") + (item.contentVeto ? " · 实验性内容否决(Beta)" : "");
                Label nameLabel = MakeLabel(rowName, 9.5f,
                    item.contentVeto ? Theme.Amber : (item.deletable ? Theme.Text : Theme.Muted), false);
                nameLabel.BackColor = Theme.Card;
                nameLabel.AutoSize = false;
                nameLabel.AutoEllipsis = true;
                nameLabel.Size = new Size(300, 24);
                nameLabel.TextAlign = ContentAlignment.MiddleLeft;
                nameLabel.Location = new Point(36, 3);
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
                sizeLabel.Size = new Size(96, 20);
                sizeLabel.TextAlign = ContentAlignment.MiddleRight;
                sizeLabel.Location = new Point(512, 5);
                sizeLabel.BackColor = Theme.Card;
                row.Controls.Add(sizeLabel);

                Label tierLabel = MakeLabel(item.tier == "high" ? "高置信" : "中置信", 7.8f, Theme.Bg, true);
                tierLabel.AutoSize = false;
                tierLabel.Size = new Size(52, 20);
                tierLabel.TextAlign = ContentAlignment.MiddleCenter;
                tierLabel.Location = new Point(616, 11);
                tierLabel.BackColor = item.tier == "high" ? Theme.Green : Theme.Amber;
                row.Controls.Add(tierLabel);

                // One ToolTip per rendered row generation (not per row); disposed in
                // ClearGroups / Dispose to avoid leaking native tooltip windows.
                if (_rowTip == null)
                {
                    _rowTip = new ToolTip();
                    _rowTip.AutoPopDelay = 12000;
                    _rowTip.InitialDelay = 350;
                    _rowTip.ReshowDelay = 100;
                }
                ToolTip tip = _rowTip;
                string aiTip = "";
                if (!string.IsNullOrEmpty(item.aiHint)) {
                    aiTip = "\r\nAI 建议: " + item.aiHint + " (" + item.aiScore.ToString("0.00") + ") · " + (item.aiReason ?? "");
                }
                string contentTip = "";
                if (!string.IsNullOrEmpty(item.contentHint) || !string.IsNullOrEmpty(item.contentSafety) ||
                    !string.IsNullOrEmpty(item.contentModelVersion) || !string.IsNullOrEmpty(item.contentReason) || item.contentVeto)
                {
                    contentTip = "\r\n实验性内容识别（Beta，仅供建议/误判风险）: ";
                    contentTip += string.IsNullOrEmpty(item.contentHint) ? "（中性）" : item.contentHint;
                    if (!string.IsNullOrEmpty(item.contentSafety)) contentTip += " [" + item.contentSafety + "]";
                    if (item.contentScore > 0) contentTip += " · 删除安全分 " + item.contentScore.ToString("0.00");
                    if (!string.IsNullOrEmpty(item.contentModelVersion)) contentTip += " · " + item.contentModelVersion;
                    if (!string.IsNullOrEmpty(item.contentReason)) contentTip += "\r\n" + item.contentReason;
                    if (item.contentVeto) contentTip += "\r\n已触发实验性内容否决：该缓存项被降级为不可自动选择（Beta）";
                }
                tip.SetToolTip(row, (item.path ?? "") + "\r\n" + (item.reason ?? "") + "\r\n规则: " + (item.ruleId ?? "") + aiTip + contentTip);
                tip.SetToolTip(nameLabel, (item.reason ?? "") + "\r\n检测: " + (item.detected ?? "") + aiTip + contentTip);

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
                    _showCleanResult = false;
                    if (binding.Item.contentVeto && cb.Checked)
                    {
                        _syncing = true;
                        cb.Checked = false;
                        _syncing = false;
                        UpdateGroupHeader(binding.Group);
                        UpdateSelectionState();
                        _cleanStatus.Text = "实验性内容识别（Beta）判定疑似用户数据，已否决该项；可在“实验性功能（Beta）”区域关闭内容识别后重新扫描。";
                        return;
                    }
                    if (binding.Item.running && cb.Checked)
                    {
                        if (IsProcessStillRunning(binding.Item.processNames))
                        {
                            _syncing = true;
                            cb.Checked = false;
                            _syncing = false;
                            UpdateGroupHeader(binding.Group);
                            UpdateSelectionState();
                            _cleanStatus.Text = "应用仍在运行，关闭后再点击复选框即可。";
                            return;
                        }
                        binding.Item.running = false;
                        binding.Item.deletable = true;
                        binding.Item.reason = "";
                        binding.NameLabel.ForeColor = Theme.Text;
                        binding.Box.Invalidate();
                        if (_current != null && _current.stats != null && _current.stats.skippedRunning > 0)
                        {
                            _current.stats.skippedRunning--;
                            _statValues["running"].Text = _current.stats.skippedRunning + " 项";
                        }
                    }
                    UpdateGroupHeader(binding.Group);
                    UpdateSelectionState();
                };
                index++;
            }

            g.HeaderCheck.CheckedChanged += delegate
            {
                if (_syncing) return;
                _showCleanResult = false;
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
            UpdateSelectedDisplay(selected.Count, bytes);
            if (!_showCleanResult)
            {
                _cleanStatus.Text = selected.Count > 0
                    ? "点击清理后仍需确认"
                    : (_scanning ? "正在扫描…" : "高置信度默认选中；中置信度需手动勾选。");
            }
            else
            {
                _cleanStatus.Text = _cleanResultText;
            }
            UpdateButtons();
        }

        private void UpdateSelectedDisplay(int count, long bytes)
        {
            if (_selectedSub == null || _selectedBig == null) return;
            _selectedSub.Text = count > 0 ? "已选 " + count + " 项" : "未选择";
            _selectedBig.Text = Fmt.Bytes(bytes);
            _selectedBig.ForeColor = Theme.Text;
        }

        private void ShowCleanResult(DeleteResult res)
        {
            if (_selectedSub == null || _selectedBig == null) return;
            _showCleanResult = true;
            long bytes = res.deletedBytes;
            if (res.deletedFiles > 0 || bytes > 0)
            {
                _selectedSub.Text = "本次清理释放";
                _selectedBig.Text = Fmt.Bytes(bytes);
                _selectedBig.ForeColor = Theme.Green;
                _cleanResultText = "已删除 " + res.deletedFiles + " 个文件，释放 " + Fmt.Bytes(bytes) +
                    (res.skippedFiles > 0 ? "；跳过 " + res.skippedFiles : "") +
                    (res.errors > 0 ? "；错误 " + res.errors : "");
            }
            else
            {
                _selectedSub.Text = "本次清理未删除";
                _selectedBig.Text = "0 B";
                _selectedBig.ForeColor = Theme.Muted;
                _cleanResultText = (res.errors > 0 || res.skippedFiles > 0)
                    ? "未删除文件：缓存被占用或无权限，关闭对应程序后重试；详见清理日志"
                    : "未删除文件：所选缓存已不存在或未发生变化";
            }
            _cleanStatus.Text = _cleanResultText;
        }

        private void UpdateButtons()
        {
            if (_cleanButton == null) return;
            _cleanButton.Enabled = !_scanning && !_deleting && !_experimentalBusy && _rows.Any(r => r.Box.Checked && r.Item.deletable);
            _refreshButton.Enabled = !_scanning && !_deleting && !_experimentalBusy;
            _selectHigh.Enabled = !_scanning && !_deleting && !_experimentalBusy && _rows.Any(r => r.Item.tier == "high" && r.Item.deletable);
            if (_selectHighLabel != null) _selectHighLabel.ForeColor = _selectHigh.Enabled ? Theme.Text : Theme.Muted;
            UpdateExperimentalButtons();
        }

        private void ScheduleRelayout()
        {
            if (_layoutQueued || IsDisposed || !IsHandleCreated) return;
            _layoutQueued = true;
            BeginInvoke((Action)delegate
            {
                _layoutQueued = false;
                if (!IsDisposed) RelayoutGroups();
            });
        }

        private void RelayoutGroups()
        {
            if (_listPanel == null) return;
            _listPanel.SuspendLayout();
            try
            {
                int w = Math.Max(360, _listPanel.ClientSize.Width - 22);
                foreach (AppGroup g in _groups)
                {
                    g.Card.SuspendLayout();
                    try
                    {
                        g.Card.Width = w;
                        g.TotalLabel.Location = new Point(Math.Max(120, w - g.TotalLabel.Width - 16), 9);
                        if (g.Chevron != null) g.Chevron.Location = new Point(Math.Max(100, g.TotalLabel.Left - 48), 9);
                        if (g.NameLabel != null && g.Chevron != null) g.NameLabel.Width = Math.Max(70, g.Chevron.Left - 50);
                        foreach (RowBinding r in g.Rows)
                        {
                            r.Row.Width = w - 16;
                            r.PathLabel.Width = Math.Max(70, r.Row.Width - 36 - 184);
                            r.SizeLabel.Location = new Point(Math.Max(100, r.Row.Width - 176), 5);
                            if (r.NameLabel != null) { r.NameLabel.AutoSize = false; r.NameLabel.AutoEllipsis = true; r.NameLabel.Width = Math.Max(80, r.SizeLabel.Left - 36 - 8); }
                            r.TierLabel.Location = new Point(Math.Max(50, r.Row.Width - 68), 11);
                        }
                    }
                    finally { g.Card.ResumeLayout(); }
                }
                LayoutGroupPositions();
            }
            finally { _listPanel.ResumeLayout(); }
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

        private int HitTestBorder()
        {
            if (WindowState == FormWindowState.Maximized || !Visible) return 0;
            Point p = Control.MousePosition;
            Rectangle r = Bounds;
            if (!r.Contains(p)) return 0;
            int b = 7;
            bool left = p.X < r.Left + b;
            bool right = p.X >= r.Right - b;
            bool top = p.Y < r.Top + b;
            bool bottom = p.Y >= r.Bottom - b;
            if (top && left) return 13;
            if (top && right) return 14;
            if (bottom && left) return 16;
            if (bottom && right) return 17;
            if (left) return 10;
            if (right) return 11;
            if (top) return 12;
            if (bottom) return 15;
            return 0;
        }

        protected override void WndProc(ref Message m)
        {
            const int WM_NCHITTEST = 0x0084;
            if (m.Msg == WM_NCHITTEST && WindowState != FormWindowState.Maximized && Visible)
            {
                base.WndProc(ref m);
                if ((int)m.Result == 1)
                {
                    Point p = PointToClient(Control.MousePosition);
                    int w = ClientSize.Width;
                    int h = ClientSize.Height;
                    int b = 6;
                    bool left = p.X < b;
                    bool right = p.X >= w - b;
                    bool top = p.Y < b;
                    bool bottom = p.Y >= h - b;
                    int hit = 0;
                    if (top && left) hit = 13;
                    else if (top && right) hit = 14;
                    else if (bottom && left) hit = 16;
                    else if (bottom && right) hit = 17;
                    else if (left) hit = 10;
                    else if (right) hit = 11;
                    else if (top) hit = 12;
                    else if (bottom) hit = 15;
                    if (hit != 0) m.Result = (IntPtr)hit;
                }
                return;
            }
            base.WndProc(ref m);
        }

        public bool PreFilterMessage(ref Message m)
        {
            if (m.Msg == 0x020A && _listHost != null && _listHost.Visible && _listHost.IsHandleCreated && (_infoPage == null || !_infoPage.Visible))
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
            if (_listScroll.Visible) _listScroll.BringToFront();
            if (_scanOverlay != null)
            {
                _scanOverlay.Bounds = new Rectangle(0, 0, Math.Max(100, _listHost.ClientSize.Width - 16), Math.Max(60, _listHost.ClientSize.Height));
                LayoutScanOverlay();
                if (_scanOverlay.Visible) _scanOverlay.BringToFront();
            }
            if (_resizeHint != null && _resizeHint.Visible) _resizeHint.BringToFront();
        }

        private void LayoutScanOverlay()
        {
            if (_scanOverlay == null || _scanTitle == null) return;
            int w = _scanOverlay.ClientSize.Width;
            int h = _scanOverlay.ClientSize.Height;
            int cardW = Math.Min(380, Math.Max(220, w - 60));
            int left = Math.Max(20, (w - cardW) / 2);
            int top = Math.Max(30, h / 2 - 70);
            _scanTitle.Location = new Point(left, top);
            _scanBar.Location = new Point(left, top + 42);
            _scanBar.Size = new Size(cardW, 10);
            _scanHint.Location = new Point(left, top + 66);
            _scanHint.AutoSize = false;
            _scanHint.Size = new Size(cardW, 22);
            _scanHint.AutoEllipsis = true;
            _scanElapsed.Location = new Point(left, top + 92);
        }

        private void ShowScanProgress()
        {
            ShowProgress("正在扫描软件缓存", "正在读取软件清单、匹配规则并统计缓存大小…");
        }

        private void ShowProgress(string title, string hint)
        {
            if (_scanOverlay == null) return;
            PositionListScroll();
            _scanTitle.Text = title;
            _scanHint.Text = hint;
            _scanOverlay.Visible = true;
            _scanOverlay.BringToFront();
            _progressWatch = System.Diagnostics.Stopwatch.StartNew();
            _scanElapsed.Text = "已用时 0 秒";
            if (_scanTimer == null)
            {
                _scanTimer = new Timer();
                _scanTimer.Interval = 200;
                _scanTimer.Tick += delegate
                {
                    if (_scanElapsed != null && !_scanElapsed.IsDisposed && _progressWatch != null)
                    {
                        _scanElapsed.Text = "已用时 " + ((int)_progressWatch.Elapsed.TotalSeconds) + " 秒";
                    }
                };
            }
            _scanTimer.Start();
            _scanBar.Start();
            if (_listScroll != null) _listScroll.Visible = false;
        }

        private void HideProgress()
        {
            if (_scanTimer != null) _scanTimer.Stop();
            if (_progressWatch != null) { _progressWatch.Stop(); _progressWatch = null; }
            if (_scanBar != null) _scanBar.Stop();
            if (_scanOverlay != null) _scanOverlay.Visible = false;
        }

        private void HideScanProgress()
        {
            HideProgress();
        }

        private void UpdateScrollBar()
        {
            if (_listPanel == null || _listScroll == null) return;
            int content = 0;
            foreach (AppGroup g in _groups) content += g.Card.Height + g.Card.Margin.Bottom;
            int viewport = Math.Max(1, _listPanel.ClientSize.Height);
            int max = Math.Max(0, content - viewport);
            int current = Math.Max(0, Math.Min(max, _scrollValue));
            bool clamped = (current != _scrollValue);
            _scrollValue = current;
            bool old = _syncingScroll;
            _syncingScroll = true;
            try
            {
                _listScroll.SetRange(content, viewport);
                _listScroll.SetValueSilent(current);
                bool needScroll = max > 0;
                if (_listScroll.Visible != needScroll) _listScroll.Visible = needScroll;
                if (needScroll) _listScroll.BringToFront();
            }
            finally { _syncingScroll = old; }
            if (clamped) LayoutGroupPositions();
        }

        private static bool IsProcessStillRunning(string[] names)
        {
            if (names == null) return false;
            foreach (string name in names)
            {
                if (string.IsNullOrWhiteSpace(name)) continue;
                try
                {
                    // Match the backend process check: strip a trailing .exe before lookup.
                    string procName = name.Trim();
                    if (procName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) procName = procName.Substring(0, procName.Length - 4);
                    if (string.IsNullOrWhiteSpace(procName)) continue;
                    System.Diagnostics.Process[] ps = System.Diagnostics.Process.GetProcessesByName(procName);
                    if (ps != null && ps.Length > 0)
                    {
                        foreach (System.Diagnostics.Process p in ps) { try { p.Dispose(); } catch { } }
                        return true;
                    }
                }
                catch { }
            }
            return false;
        }

        private void ReportUiError(string label, Exception ex)
        {
            if (IsDisposed) return;
            string msg = label + "：" + (ex != null ? ex.Message : "未知错误");
            try { if (_cleanStatus != null) _cleanStatus.Text = msg; } catch { }
            try { if (_expStatus != null) _expStatus.Text = "操作失败（Beta）：" + (ex != null ? ex.Message : "未知错误"); } catch { }
            _lastLog = msg + "\r\n时间：" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
            try { UpdateButtons(); UpdateExperimentalButtons(); } catch { }
        }

        private async Task CleanSelected()
        {
            if (_scanning || _deleting || _experimentalBusy) return;
            List<CacheItem> selected = _rows.Where(r => r.Box.Checked && r.Item.deletable).Select(r => r.Item).ToList();
            if (selected.Count == 0) return;
            long bytes = selected.Sum(i => i.sizeBytes);
            string msg = "将删除 " + selected.Count + " 个缓存目录（约 " + Fmt.Bytes(bytes) + "）。\r\n\r\n" +
                "只清理规则命中的缓存内容，不会删除聊天记录、草稿、存档、登录态、Office 文档或源码；\r\n" +
                "运行中的软件会被跳过；清理后不可恢复。\r\n\r\n确认清理？";
            DialogResult answer = MessageBox.Show(this, msg, "确认清理", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            string selFile = null;
            string error = null;
            DeleteResult res = null;
            _showCleanResult = false;
            _deleting = true;
            UpdateButtons();
            UpdateExperimentalButtons();
            ShowProgress("正在清理所选缓存", "正在删除已确认的缓存内容，不会处理未选项目…");
            try
            {
                List<string> keys = selected.Select(i => i.key).ToList();
                bool enableContent = _experimentalContentEnabled;
                selFile = Path.Combine(PsBridge.WorkDir, "selection-" + Guid.NewGuid().ToString("N") + ".json");
                JavaScriptSerializer ser = new JavaScriptSerializer();
                // The selection carries the content-analysis state used for the scan so
                // deletion rescans with the same setting and honors content vetoes.
                File.WriteAllText(selFile, ser.Serialize(new Dictionary<string, object> { { "keys", keys }, { "enableContent", enableContent } }), new UTF8Encoding(false));
                try
                {
                    string json = await Task.Run(() => PsBridge.Invoke("delete", selFile));
                    ser.MaxJsonLength = 8 * 1024 * 1024;
                    res = ser.Deserialize<DeleteResult>(json);
                    if (res == null) error = "清理返回为空";
                    else if (!res.ok) error = res.error ?? "清理失败";
                }
                catch (Exception ex) { error = ex.Message; }
            }
            catch (Exception ex)
            {
                error = "无法写入清理选择文件：" + ex.Message;
            }
            finally
            {
                _deleting = false;
                HideProgress();
                try { if (!string.IsNullOrEmpty(selFile)) File.Delete(selFile); } catch { }
                if (!IsDisposed)
                {
                    UpdateButtons();
                    UpdateExperimentalButtons();
                }
            }
            if (IsDisposed) return;
            if (error != null)
            {
                _showCleanResult = false;
                _cleanStatus.Text = "清理失败：" + error;
                _lastLog = "清理失败：" + error + "\r\n时间：" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
                UpdateButtons();
                UpdateExperimentalButtons();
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
            ShowCleanResult(res);
            await StartScan();
        }

        private void ShowRulesInfo()
        {
            List<InfoBlock> blocks = new List<InfoBlock>();
            if (_current == null || _current.db == null)
            {
                blocks.Add(new InfoBlock("状态", "尚未完成扫描，暂无规则库版本信息。"));
                ShowInfoPage("规则库", "本地内置规则库 · 离线运行", blocks, _navRules);
                return;
            }
            ScanDb db = _current.db;
            blocks.Add(new InfoBlock("版本信息",
                "规则库版本：" + db.version + "\r\n" +
                "发布日期：" + db.publishedAt + "\r\n" +
                "Schema：v" + db.schemaVersion + "\r\n" +
                "软件家族：" + db.apps + " 个\r\n" +
                "缓存规则：" + db.rules + " 条"));
            blocks.Add(new InfoBlock("覆盖范围",
                "浏览器与邮件：Chrome、Edge、Brave、Vivaldi、Opera、Firefox、Thunderbird\r\n" +
                "通讯与协作：Discord、Slack、Teams classic、Zoom、Notion、Obsidian、Postman\r\n" +
                "开发工具：VS Code、npm、pip、NuGet、Yarn、pnpm、Go build、JetBrains、Composer\r\n" +
                "游戏启动器：Steam、Epic、Battle.net、Ubisoft\r\n" +
                "显卡与系统：NVIDIA、AMD、Intel、D3DSCache\r\n" +
                "影音创作：CapCut、剪映、Spotify、Adobe Acrobat"));
            blocks.Add(new InfoBlock("更新与隐私",
                "当前为本地内置规则库；联网更新与签名校验在下一阶段接入。\r\n" +
                "算法完全离线，不上传扫描结果。\r\n" +
                "高置信度仍需用户确认才会删除；运行中的软件会被跳过；通用匹配均为中置信度。"));
            ShowInfoPage("规则库", "本地内置规则库 · 离线运行", blocks, _navRules);
        }

        private void ShowLog()
        {
            List<InfoBlock> blocks = new List<InfoBlock>();
            blocks.Add(new InfoBlock("最后一次清理", _lastLog));
            blocks.Add(new InfoBlock("日志说明", "日志只保存在本次运行的内存中，退出后清空，不上传。"));
            ShowInfoPage("清理日志", "仅保留本次运行的最后一次清理结果", blocks, _navLog);
        }

        private void ShowSettings()
        {
            List<InfoBlock> blocks = new List<InfoBlock>();
            blocks.Add(new InfoBlock("运行方式",
                "CacheSluice " + _version + " · GUI 预览版。\r\n" +
                "当前为本地内置规则库；联网更新与签名校验在下一阶段接入。\r\n" +
                "本地离线运行；不发起网络请求，无遥测。"));
            blocks.Add(new InfoBlock("清理规则",
                "只清理规则命中的缓存目录；运行中的软件跳过（关闭后可点击复选框重新检测）；删除前会重新扫描并校验；始终保留 never 列表中的文件。"));
            blocks.Add(new InfoBlock("实验性功能（Beta，默认关闭）",
                "• 动态压缩（Beta）：使用 NTFS 透明压缩（FSCTL_SET_COMPRESSION）仅修改你所选缓存目录内普通文件的压缩属性，不删除文件、不替换为自定义压缩包，应用读写无感知。\r\n" +
                "  风险：实验性功能，可能影响个别程序兼容性/性能或产生误判；默认关闭，启用需确认，每次执行“压缩所选/解压所选”还需再次确认。\r\n" +
                "  保护：只对当前扫描中你显式勾选且可清理的候选生效；跳过 never 列表、受保护路径、用户数据/文档/存档、EFS/稀疏/已压缩/被占用文件；仅支持本地固定 NTFS 盘。\r\n" +
                "  回退：实测收益≤阈值自动回滚；“解压所选”取消压缩属性；操作日志默认在 %LOCALAPPDATA%\\CacheSluice\\compression-journal.jsonl，可由引擎按日志撤销。\r\n" +
                "• 内容识别（Beta）：本地 KB 级 CNN 仅抽样读取每个文件最多 4KB（每候选最多 12 个文件），输出内容类别与删除安全建议（content* 字段）。\r\n" +
                "  风险：模型仅用合成数据训练（ml/gen_content_dataset.py），对真实数据可能误判；结果仅作实验性建议，高置信用户数据证据会否决自动可清理状态，不改变 never/PathGuard/运行中跳过。\r\n" +
                "  隐私：完全离线进程内推理，不联网、不上传、不写日志；模型或文件缺失/损坏时中性降级。\r\n" +
                "• 以上两项均为实验性（Beta）选项，不构成默认安全功能；关闭并重新扫描后内容识别结果恢复中性。"));
            blocks.Add(new InfoBlock("免责声明",
                "1. 本软件按“现状”提供，不作任何明示或默示的保证，包括但不限于适销性、特定用途适用性及不侵权的保证。\r\n" +
                "2. 缓存识别与清理结果受软件版本、运行状态、权限及系统环境影响。用户应在确认清理范围后自行决定是否执行，并自行承担使用风险。\r\n" +
                "3. 在适用法律允许的最大范围内，开发者及贡献者不对因使用或无法使用本软件造成的任何直接、间接、偶然、特殊或后果性损失承担责任，包括但不限于数据丢失、业务中断或设备损坏，即使已被告知发生该等损失的可能性。\r\n" +
                "4. 本软件不构成任何专业、法律或安全建议；用户应遵守其所在地区法律法规及软件许可协议。本声明不排除或限制依法不得排除或限制的责任。"));
            ShowInfoPage("设置", "CacheSluice " + _version + " · 本地离线", blocks, _navSettings);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_rowTip != null) { try { _rowTip.Dispose(); } catch { } _rowTip = null; }
                if (_scanTimer != null) { try { _scanTimer.Stop(); } catch { } }
            }
            base.Dispose(disposing);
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
            AppContext.SetSwitch("Switch.System.IO.UseLegacyPathHandling", false);
            AppContext.SetSwitch("Switch.System.IO.BlockLongPaths", false);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            try
            {
                PsBridge.Init();
            }
            catch (Exception ex)
            {
                MessageBox.Show("CacheSluice 无法初始化：\n" + ex.Message, "CacheSluice", MessageBoxButtons.OK, MessageBoxIcon.Error);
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
