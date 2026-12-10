# ==========================================================
#  Fortnite Crosshair Overlay - PS5 / PS4 controller only
#  - Fixed size crosshair (no bloom)
#  - Moves a little with your right stick like Fortnite's Tweak Zone
#  F8 = show/hide crosshair     F9 = quit
#  F5 = start/stop logging (for calibration)
#  F10 = settings window
#  F6 = re-centre (use after changing resolution or fullscreen mode)
# ==========================================================

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

try {
Add-Type -ErrorAction Stop -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using System.IO;
using System.Globalization;
using System.Text.RegularExpressions;

public class CrosshairOverlay : Form
{
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] private static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    // ---------- PlayStation controller (raw HID, read-only, shared with the game) ----------
    [StructLayout(LayoutKind.Sequential)]
    private struct SP_DEVICE_INTERFACE_DATA { public int cbSize; public Guid InterfaceClassGuid; public int Flags; public IntPtr Reserved; }
    [StructLayout(LayoutKind.Sequential)]
    private struct HIDD_ATTRIBUTES { public int Size; public ushort VendorID; public ushort ProductID; public ushort VersionNumber; }
    [StructLayout(LayoutKind.Sequential)]
    private struct HIDP_CAPS
    {
        public ushort Usage, UsagePage, InputReportByteLength, OutputReportByteLength, FeatureReportByteLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
        public ushort NumberLinkCollectionNodes, NumberInputButtonCaps, NumberInputValueCaps, NumberInputDataIndices;
        public ushort NumberOutputButtonCaps, NumberOutputValueCaps, NumberOutputDataIndices;
        public ushort NumberFeatureButtonCaps, NumberFeatureValueCaps, NumberFeatureDataIndices;
    }
    [DllImport("hid.dll")] private static extern void HidD_GetHidGuid(out Guid g);
    [DllImport("hid.dll")] private static extern bool HidD_GetAttributes(IntPtr h, ref HIDD_ATTRIBUTES a);
    [DllImport("hid.dll")] private static extern bool HidD_GetPreparsedData(IntPtr h, out IntPtr pp);
    [DllImport("hid.dll")] private static extern bool HidD_FreePreparsedData(IntPtr pp);
    [DllImport("hid.dll")] private static extern int HidP_GetCaps(IntPtr pp, out HIDP_CAPS caps);
    [DllImport("setupapi.dll", SetLastError = true)] private static extern IntPtr SetupDiGetClassDevs(ref Guid g, IntPtr enumerator, IntPtr hwnd, int flags);
    [DllImport("setupapi.dll", SetLastError = true)] private static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr devInfo, ref Guid g, int index, ref SP_DEVICE_INTERFACE_DATA d);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Auto)] private static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr set, ref SP_DEVICE_INTERFACE_DATA d, IntPtr detail, int size, out int required, IntPtr devInfo);
    [DllImport("setupapi.dll")] private static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)] private static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool ReadFile(IntPtr h, byte[] buf, int n, out int read, IntPtr overlapped);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr h);
    private static readonly IntPtr BadHandle = new IntPtr(-1);

    // ---- Crosshair look ----
    public static Color LineColor = Color.White;
    public static Color OutlineColor = Color.Black;
    public static bool ShowLines = true, ShowDot = true, ShowOutline = true;
    public static int LineLength = 7, LineThickness = 2, Gap = 5, DotSize = 2, OutlineSize = 1;
    public static int OffsetX = 0, OffsetY = 0;

    // ---- Tweak Zone ----
    public static bool TweakEnabled = true;
    public static bool TweakOnlyWhenAiming = false;
    public static float TweakZone = 15f;          // percent of right stick travel
    public static float TweakSensitivity = 2f;    // Fortnite "Tweak Sensitivity / Offset"
    public static float PixelsPerSensitivity = 6f; // how far (px) the crosshair moves per 1.0 sensitivity
    public static float TweakCurve = 1.4f;         // response curve: 1 = linear, higher = gentler for small stick movements
    public static float VerticalScale = 1.1f;      // extra up/down movement compared to left/right
    public static float Smoothing = 60f;           // how quickly it follows the stick
    public static string ScriptPath = "";
    public static float StickDeadzone = 8f;        // right stick deadzone percent (stops drift)
    public static bool InvertY = false;
    public static int TriggerThreshold = 40;

    // ---- Hotkeys ----
    public static int KeyToggle = 0x77, KeyQuit = 0x78, KeyCentre = 0x75;
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    public static float ReferenceHeight = 1080f;  // tweak distance was measured at 1080p
    private bool wasCentre;
    private double fitTimer;


    // ---- Logging (F5) ----
    public static int KeyLog = 0x74, KeySettings = 0x79;
    private bool wasSettings;
    private SettingsForm settingsForm;
    public static int CaptureSize = 96;
    private bool logging, wasLog;
    private StreamWriter csv;
    private FileStream img;
    private Bitmap capBmp;
    private Graphics capG;
    private byte[] grayBuf, rowBuf;
    private double nextCap, logStart;
    private int frameNo;
    private string logText = "";
    private volatile int padL2;

    private volatile bool padConnected, padAds;
    private volatile float padRX, padRY;
    private float offX, offY;
    private bool wasToggle, showXhair = true;
    private string status = "";
    private double statusUntil;
    private Stopwatch clock = Stopwatch.StartNew();
    private double last, topmostTimer;
    private System.Windows.Forms.Timer timer;
    private SolidBrush lineBrush, outlineBrush;

    public static void Init() { SetProcessDPIAware(); }

    public CrosshairOverlay()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        Bounds = Screen.PrimaryScreen.Bounds;
        BackColor = Color.Magenta;
        TransparencyKey = Color.Magenta;
        DoubleBuffered = true;
        Text = "Crosshair";
        lineBrush = new SolidBrush(LineColor);
        outlineBrush = new SolidBrush(OutlineColor);

        timer = new System.Windows.Forms.Timer();
        timer.Interval = 5;
        timer.Tick += Tick;
        timer.Start();

        Thread t = new Thread(ControllerLoop);
        t.IsBackground = true;
        t.Start();
    }

    // Click-through, never steals focus, hidden from Alt+Tab
    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x80000 | 0x20 | 0x80 | 0x8 | 0x08000000;
            return cp;
        }
    }
    protected override bool ShowWithoutActivation { get { return true; } }

    private static bool Down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }

    private void Tick(object sender, EventArgs e)
    {
        double now = clock.Elapsed.TotalSeconds;
        float dt = (float)(now - last);
        last = now;
        if (dt > 0.1f) dt = 0.1f;

        if (Down(KeyQuit)) { timer.Stop(); StopLog(); Application.Exit(); return; }
        bool sk = Down(KeySettings);
        if (sk && !wasSettings) OpenSettings();
        wasSettings = sk;
        bool lk = Down(KeyLog);
        if (lk && !wasLog) { if (logging) StopLog(); else StartLog(now); }
        wasLog = lk;
        bool toggle = Down(KeyToggle);
        if (toggle && !wasToggle) { showXhair = !showXhair; Invalidate(); }
        wasToggle = toggle;

        // ---- Re-centre: F6, plus automatic check twice a second ----
        bool ck = Down(KeyCentre);
        if (ck && !wasCentre) FitToScreen(true);
        wasCentre = ck;
        fitTimer += dt;
        if (fitTimer > 0.5) { fitTimer = 0; FitToScreen(false); }

        // status message shortly after start
        if (statusUntil == 0 && now > 2.5)
        {
            status = padConnected ? "PS controller connected  (F10 = settings, F6 = re-centre)" : "No PS controller found - plug it in, it will connect automatically";
            statusUntil = now + 5;
            Invalidate(new Rectangle(0, 0, 900, 60));
        }
        if (statusUntil > 0 && now > statusUntil && status != "")
        {
            status = "";
            Invalidate(new Rectangle(0, 0, 900, 60));
        }

        // ---- Tweak Zone: crosshair position follows small right stick movements ----
        float rx = padRX, ry = padRY;
        if (InvertY) ry = -ry;
        float mag = (float)Math.Sqrt(rx * rx + ry * ry);
        float zone = TweakZone / 100f;
        float dead = StickDeadzone / 100f;
        bool active = TweakEnabled && padConnected && zone > dead && (!TweakOnlyWhenAiming || padAds);

        float tx = 0f, ty = 0f;
        if (active && mag > dead)
        {
            // 0 at the deadzone edge, 1 at the tweak zone edge (stays at 1 beyond it)
            float amt = Math.Min(1f, (mag - dead) / (zone - dead));
            amt = (float)Math.Pow(amt, TweakCurve);
            float dist = amt * TweakSensitivity * PixelsPerSensitivity * (ClientSize.Height / ReferenceHeight);
            tx = rx / mag * dist;
            ty = ry / mag * dist * VerticalScale;
        }
        float k = Math.Min(1f, Smoothing * dt);
        offX += (tx - offX) * k;
        offY += (ty - offY) * k;
        if (tx == 0f && Math.Abs(offX) < 0.05f) offX = 0f;
        if (ty == 0f && Math.Abs(offY) < 0.05f) offY = 0f;

        topmostTimer += dt;
        if (topmostTimer > 1.0)
        {
            topmostTimer = 0;
            SetWindowPos(Handle, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
        }

        if (logging && now >= nextCap)
        {
            nextCap = Math.Max(nextCap + 1.0 / 30.0, now - 0.01);
            CaptureFrame(now, rx, ry);
        }

        int r = (int)(TweakSensitivity * PixelsPerSensitivity * Math.Max(1f, VerticalScale)) + Gap + LineLength + OutlineSize + DotSize + 12;
        Invalidate(new Rectangle(ClientSize.Width / 2 + OffsetX - r, ClientSize.Height / 2 + OffsetY - r, r * 2, r * 2));
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        if (status != "")
        {
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.SingleBitPerPixelGridFit;
            using (Font f = new Font("Segoe UI", 14, FontStyle.Bold))
            {
                g.DrawString(status, f, Brushes.Black, 22, 22);
                g.DrawString(status, f, Brushes.White, 20, 20);
            }
        }
        if (logText != "")
        {
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.SingleBitPerPixelGridFit;
            using (Font f = new Font("Segoe UI", 12, FontStyle.Bold))
            {
                g.DrawString(logText, f, Brushes.Black, 22, 102);
                g.DrawString(logText, f, Brushes.Red, 20, 100);
            }
        }
        if (!showXhair) return;
        g.SmoothingMode = SmoothingMode.None;
        if (ShowOutline && OutlineSize > 0) DrawAll(g, outlineBrush, OutlineSize);
        DrawAll(g, lineBrush, 0);
    }

    private void DrawAll(Graphics g, Brush b, int o)
    {
        int cx = ClientSize.Width / 2 + OffsetX + (int)Math.Round(offX);
        int cy = ClientSize.Height / 2 + OffsetY + (int)Math.Round(offY);
        int t = LineThickness, L = LineLength, h = LineThickness / 2;

        if (ShowLines && L > 0 && t > 0)
        {
            Bar(g, b, o, cx - h, cy - Gap - L, t, L);   // top
            Bar(g, b, o, cx - h, cy + Gap, t, L);       // bottom
            Bar(g, b, o, cx - Gap - L, cy - h, L, t);   // left
            Bar(g, b, o, cx + Gap, cy - h, L, t);       // right
        }
        if (ShowDot && DotSize > 0) Bar(g, b, o, cx - DotSize / 2, cy - DotSize / 2, DotSize, DotSize);
    }

    public void RefreshLook()
    {
        lineBrush.Color = LineColor;
        outlineBrush.Color = OutlineColor;
        Invalidate();
    }

    private void OpenSettings()
    {
        if (settingsForm == null || settingsForm.IsDisposed) settingsForm = new SettingsForm(this);
        settingsForm.Show();
        settingsForm.WindowState = FormWindowState.Normal;
        settingsForm.Activate();
    }

    public static string Dollar { get { return ((char)36).ToString(); } }

    public static string SetRaw(string text, string name, string raw)
    {
        return Regex.Replace(text, "(?m)^(\\" + Dollar + name + "\\s*=\\s*)(\\S+)", delegate(Match m) { return m.Groups[1].Value + raw; });
    }

    public static string Hex(Color c) { return "#" + c.R.ToString("X2") + c.G.ToString("X2") + c.B.ToString("X2"); }

    public static bool SaveLook()
    {
        try
        {
            if (ScriptPath == "" || !File.Exists(ScriptPath)) return false;
            string t = File.ReadAllText(ScriptPath);
            string T = Dollar + "true", F = Dollar + "false";
            CultureInfo ci = CultureInfo.InvariantCulture;
            t = SetRaw(t, "Color", "\"" + Hex(LineColor) + "\"");
            t = SetRaw(t, "OutlineColor", "\"" + Hex(OutlineColor) + "\"");
            t = SetRaw(t, "LineLength", LineLength.ToString(ci));
            t = SetRaw(t, "LineThickness", LineThickness.ToString(ci));
            t = SetRaw(t, "Gap", Gap.ToString(ci));
            t = SetRaw(t, "DotSize", DotSize.ToString(ci));
            t = SetRaw(t, "OutlineSize", OutlineSize.ToString(ci));
            t = SetRaw(t, "ShowLines", ShowLines ? T : F);
            t = SetRaw(t, "ShowDot", ShowDot ? T : F);
            t = SetRaw(t, "ShowOutline", ShowOutline ? T : F);
            t = SetRaw(t, "TweakZone", TweakZone.ToString("0.#", ci));
            t = SetRaw(t, "TweakSensitivity", TweakSensitivity.ToString("0.0#", ci));
            t = SetRaw(t, "OffsetX", OffsetX.ToString(ci));
            t = SetRaw(t, "OffsetY", OffsetY.ToString(ci));
            File.WriteAllText(ScriptPath, t);
            return true;
        }
        catch { return false; }
    }

    private void StartLog(double now)
    {
        try
        {
            string baseDir = (ScriptPath != "") ? Path.GetDirectoryName(ScriptPath) : Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
            string dir = Path.Combine(baseDir, "logs");
            Directory.CreateDirectory(dir);
            string stamp = DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss");
            string basePath = Path.Combine(dir, "log_" + stamp);
            csv = new StreamWriter(basePath + ".csv");
            Rectangle sb = Bounds;
            csv.WriteLine("# screen=" + sb.Width + "x" + sb.Height + " capture=" + CaptureSize + "x" + CaptureSize + " gray8"
                + " tweak_zone=" + TweakZone.ToString(CultureInfo.InvariantCulture)
                + " tweak_sens=" + TweakSensitivity.ToString(CultureInfo.InvariantCulture)
                + " pixels_per_sens=" + PixelsPerSensitivity.ToString(CultureInfo.InvariantCulture)
                + " curve=" + TweakCurve.ToString(CultureInfo.InvariantCulture)
                + " vertical_scale=" + VerticalScale.ToString(CultureInfo.InvariantCulture)
                + " deadzone=" + StickDeadzone.ToString(CultureInfo.InvariantCulture)
                + " smoothing=" + Smoothing.ToString(CultureInfo.InvariantCulture)
                + " offset=" + OffsetX + "," + OffsetY);
            csv.WriteLine("frame,time,rx,ry,l2,overlay_x,overlay_y");
            img = new FileStream(basePath + ".gray", FileMode.Create, FileAccess.Write);
            capBmp = new Bitmap(CaptureSize, CaptureSize, PixelFormat.Format24bppRgb);
            capG = Graphics.FromImage(capBmp);
            grayBuf = new byte[CaptureSize * CaptureSize];
            frameNo = 0; logStart = now; nextCap = now;
            logging = true;
            logText = "REC (F5 to stop)  " + Path.GetFileName(basePath);
        }
        catch (Exception ex) { logging = false; logText = "Log failed: " + ex.Message; }
        Invalidate(new Rectangle(0, 95, 1600, 40));
    }

    private void StopLog()
    {
        if (!logging) return;
        logging = false;
        try { csv.Flush(); csv.Close(); } catch { }
        try { img.Flush(); img.Close(); } catch { }
        try { capG.Dispose(); capBmp.Dispose(); } catch { }
        logText = "Saved " + frameNo + " frames to the logs folder";
        Invalidate(new Rectangle(0, 95, 1600, 40));
    }

    private void CaptureFrame(double now, float rx, float ry)
    {
        try
        {
            Rectangle sb = Bounds;
            int sx = sb.Left + sb.Width / 2 + OffsetX - CaptureSize / 2;
            int sy = sb.Top + sb.Height / 2 + OffsetY - CaptureSize / 2;
            // plain screen copy (no CAPTUREBLT) leaves out layered windows, so this overlay is not in the image
            capG.CopyFromScreen(sx, sy, 0, 0, new Size(CaptureSize, CaptureSize), CopyPixelOperation.SourceCopy);
            BitmapData bd = capBmp.LockBits(new Rectangle(0, 0, CaptureSize, CaptureSize), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
            try
            {
                if (rowBuf == null || rowBuf.Length != bd.Stride) rowBuf = new byte[bd.Stride];
                for (int y = 0; y < CaptureSize; y++)
                {
                    Marshal.Copy(IntPtr.Add(bd.Scan0, y * bd.Stride), rowBuf, 0, bd.Stride);
                    for (int x = 0; x < CaptureSize; x++)
                    {
                        int b = rowBuf[x * 3], gg = rowBuf[x * 3 + 1], rr = rowBuf[x * 3 + 2];
                        grayBuf[y * CaptureSize + x] = (byte)((rr * 299 + gg * 587 + b * 114) / 1000);
                    }
                }
            }
            finally { capBmp.UnlockBits(bd); }
            img.Write(grayBuf, 0, grayBuf.Length);
            csv.WriteLine(frameNo + "," + (now - logStart).ToString("0.0000", CultureInfo.InvariantCulture) + ","
                + rx.ToString("0.0000", CultureInfo.InvariantCulture) + "," + ry.ToString("0.0000", CultureInfo.InvariantCulture) + ","
                + padL2 + "," + offX.ToString("0.00", CultureInfo.InvariantCulture) + "," + offY.ToString("0.00", CultureInfo.InvariantCulture));
            frameNo++;
            if (frameNo % 30 == 0)
            {
                logText = "REC " + (frameNo / 30) + "s (F5 to stop)";
                Invalidate(new Rectangle(0, 95, 1600, 40));
            }
        }
        catch { }
    }

    public void FitToScreen(bool announce)
    {
        int w = GetSystemMetrics(0), h = GetSystemMetrics(1);
        if (w <= 0 || h <= 0) { Rectangle sb = Screen.PrimaryScreen.Bounds; w = sb.Width; h = sb.Height; }
        Rectangle want = new Rectangle(0, 0, w, h);
        bool changed = Bounds != want;
        if (changed) Bounds = want;
        if (changed || announce)
        {
            status = "Centred for " + w + " x " + h;
            statusUntil = clock.Elapsed.TotalSeconds + 3;
            Invalidate();
        }
        SetWindowPos(Handle, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
    }

    private static void Bar(Graphics g, Brush b, int o, int x, int y, int w, int h)
    {
        g.FillRectangle(b, x - o, y - o, w + 2 * o, h + 2 * o);
    }

    // Finds a DualSense / DualSense Edge / DualShock 4 and opens it for shared reading
    private IntPtr FindController(out bool isDualSense, out int reportLen)
    {
        isDualSense = false; reportLen = 0;
        Guid g; HidD_GetHidGuid(out g);
        IntPtr set = SetupDiGetClassDevs(ref g, IntPtr.Zero, IntPtr.Zero, 0x12);
        if (set == BadHandle) return BadHandle;
        try
        {
            for (int i = 0; ; i++)
            {
                SP_DEVICE_INTERFACE_DATA d = new SP_DEVICE_INTERFACE_DATA();
                d.cbSize = Marshal.SizeOf(typeof(SP_DEVICE_INTERFACE_DATA));
                if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref g, i, ref d)) break;

                int need;
                SetupDiGetDeviceInterfaceDetail(set, ref d, IntPtr.Zero, 0, out need, IntPtr.Zero);
                if (need <= 0) continue;
                IntPtr detail = Marshal.AllocHGlobal(need);
                string path;
                try
                {
                    Marshal.WriteInt32(detail, IntPtr.Size == 8 ? 8 : 4 + Marshal.SystemDefaultCharSize);
                    if (!SetupDiGetDeviceInterfaceDetail(set, ref d, detail, need, out need, IntPtr.Zero)) continue;
                    path = Marshal.PtrToStringAuto(IntPtr.Add(detail, 4));
                }
                finally { Marshal.FreeHGlobal(detail); }

                IntPtr probe = CreateFile(path, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
                if (probe == BadHandle) continue;
                HIDD_ATTRIBUTES a = new HIDD_ATTRIBUTES();
                a.Size = Marshal.SizeOf(typeof(HIDD_ATTRIBUTES));
                bool ok = HidD_GetAttributes(probe, ref a);
                CloseHandle(probe);
                if (!ok || a.VendorID != 0x054C) continue;
                bool ds = a.ProductID == 0x0CE6 || a.ProductID == 0x0DF2;
                bool ds4 = a.ProductID == 0x05C4 || a.ProductID == 0x09CC;
                if (!ds && !ds4) continue;

                IntPtr h = CreateFile(path, 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
                if (h == BadHandle) continue;
                IntPtr pp;
                int len = 0;
                if (HidD_GetPreparsedData(h, out pp))
                {
                    HIDP_CAPS caps;
                    HidP_GetCaps(pp, out caps);
                    len = caps.InputReportByteLength;
                    HidD_FreePreparsedData(pp);
                }
                if (len <= 0) { CloseHandle(h); continue; }
                isDualSense = ds; reportLen = len;
                return h;
            }
        }
        finally { SetupDiDestroyDeviceInfoList(set); }
        return BadHandle;
    }

    private void ControllerLoop()
    {
        while (true)
        {
            bool ds; int len;
            IntPtr h = BadHandle;
            try { h = FindController(out ds, out len); } catch { ds = false; len = 0; }
            if (h == BadHandle) { Thread.Sleep(2000); continue; }

            padConnected = true;
            byte[] b = new byte[Math.Max(len, 80)];
            int read;
            while (ReadFile(h, b, len, out read, IntPtr.Zero) && read > 10)
            {
                int p; bool full;
                if (ds && b[0] == 0x01 && len == 64) { p = 1; full = true; }       // DualSense USB
                else if (ds && b[0] == 0x31)         { p = 2; full = true; }       // DualSense Bluetooth
                else if (b[0] == 0x01)               { p = 1; full = false; }      // DS4 USB / basic Bluetooth
                else if (b[0] == 0x11)               { p = 3; full = false; }      // DS4 Bluetooth
                else continue;

                byte rx = b[p + 2], ry = b[p + 3], l2;
                l2 = full ? b[p + 4] : b[p + 7];

                padRX = (rx - 128) / 127f;
                padRY = (ry - 128) / 127f;
                padAds = l2 > TriggerThreshold;
                padL2 = l2;
            }

            CloseHandle(h);
            padConnected = false;
            padRX = 0f; padRY = 0f; padAds = false;
            Thread.Sleep(1000);
        }
    }
}

public class SettingsForm : Form
{
    private CrosshairOverlay ov;
    private Button lineColorBtn, outlineColorBtn;
    private Label saveLabel;
    private TableLayoutPanel grid;

    public SettingsForm(CrosshairOverlay overlay)
    {
        ov = overlay;
        Text = "Crosshair Settings";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        TopMost = true;
        StartPosition = FormStartPosition.CenterScreen;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        Font = new Font("Segoe UI", 10);
        Padding = new Padding(12);

        grid = new TableLayoutPanel();
        grid.ColumnCount = 2;
        grid.AutoSize = true;
        grid.Dock = DockStyle.Fill;
        Controls.Add(grid);

        Header("Crosshair");
        lineColorBtn = ColorRow("Line colour", true);
        Check("Show lines", CrosshairOverlay.ShowLines, delegate(bool v) { CrosshairOverlay.ShowLines = v; });
        Num("Line length", CrosshairOverlay.LineLength, 0, 60, 1, 0, delegate(decimal v) { CrosshairOverlay.LineLength = (int)v; });
        Num("Line thickness", CrosshairOverlay.LineThickness, 1, 20, 1, 0, delegate(decimal v) { CrosshairOverlay.LineThickness = (int)v; });
        Num("Gap from centre", CrosshairOverlay.Gap, 0, 60, 1, 0, delegate(decimal v) { CrosshairOverlay.Gap = (int)v; });
        Check("Middle dot", CrosshairOverlay.ShowDot, delegate(bool v) { CrosshairOverlay.ShowDot = v; });
        Num("Dot size", CrosshairOverlay.DotSize, 1, 20, 1, 0, delegate(decimal v) { CrosshairOverlay.DotSize = (int)v; });

        Header("Outline");
        Check("Show outline", CrosshairOverlay.ShowOutline, delegate(bool v) { CrosshairOverlay.ShowOutline = v; });
        outlineColorBtn = ColorRow("Outline colour", false);
        Num("Outline size", CrosshairOverlay.OutlineSize, 1, 5, 1, 0, delegate(decimal v) { CrosshairOverlay.OutlineSize = (int)v; });

        Header("Tweak Zone (copy from Fortnite)");
        Num("Tweak Zone %", (decimal)CrosshairOverlay.TweakZone, 0, 100, 1, 0, delegate(decimal v) { CrosshairOverlay.TweakZone = (float)v; });
        Num("Tweak Sensitivity", (decimal)CrosshairOverlay.TweakSensitivity, 0, 10, 0.1m, 1, delegate(decimal v) { CrosshairOverlay.TweakSensitivity = (float)v; });

        Header("Position nudge");
        Num("Offset X", CrosshairOverlay.OffsetX, -200, 200, 1, 0, delegate(decimal v) { CrosshairOverlay.OffsetX = (int)v; });
        Num("Offset Y", CrosshairOverlay.OffsetY, -200, 200, 1, 0, delegate(decimal v) { CrosshairOverlay.OffsetY = (int)v; });

        FlowLayoutPanel buttons = new FlowLayoutPanel();
        buttons.AutoSize = true;
        buttons.Margin = new Padding(0, 14, 0, 0);
        Button save = new Button(); save.Text = "Save"; save.AutoSize = true;
        save.Click += delegate { saveLabel.Text = CrosshairOverlay.SaveLook() ? "Saved" : "Save failed"; };
        Button centre = new Button(); centre.Text = "Re-centre (F6)"; centre.AutoSize = true;
        centre.Click += delegate { ov.FitToScreen(true); };
        Button close = new Button(); close.Text = "Close"; close.AutoSize = true;
        close.Click += delegate { Close(); };
        saveLabel = new Label(); saveLabel.AutoSize = true; saveLabel.Margin = new Padding(10, 8, 0, 0);
        buttons.Controls.Add(save); buttons.Controls.Add(centre); buttons.Controls.Add(close); buttons.Controls.Add(saveLabel);
        grid.Controls.Add(buttons);
        grid.SetColumnSpan(buttons, 2);
    }

    private void Changed() { ov.RefreshLook(); if (saveLabel != null) saveLabel.Text = "Not saved yet"; }

    private void Header(string text)
    {
        Label l = new Label();
        l.Text = text; l.AutoSize = true;
        l.Font = new Font("Segoe UI", 10, FontStyle.Bold);
        l.Margin = new Padding(0, 10, 0, 4);
        grid.Controls.Add(l);
        grid.SetColumnSpan(l, 2);
    }

    private Label RowLabel(string text)
    {
        Label l = new Label(); l.Text = text; l.AutoSize = true; l.Margin = new Padding(0, 6, 16, 0);
        grid.Controls.Add(l);
        return l;
    }

    private void Num(string text, decimal value, decimal min, decimal max, decimal step, int decimals, Action<decimal> apply)
    {
        RowLabel(text);
        NumericUpDown n = new NumericUpDown();
        n.Minimum = min; n.Maximum = max; n.Increment = step; n.DecimalPlaces = decimals; n.Width = 90;
        n.Value = Math.Max(min, Math.Min(max, value));
        n.ValueChanged += delegate { apply(n.Value); Changed(); };
        grid.Controls.Add(n);
    }

    private void Check(string text, bool value, Action<bool> apply)
    {
        RowLabel(text);
        CheckBox c = new CheckBox(); c.Checked = value; c.AutoSize = true; c.Margin = new Padding(3, 6, 0, 0);
        c.CheckedChanged += delegate { apply(c.Checked); Changed(); };
        grid.Controls.Add(c);
    }

    private Button ColorRow(string text, bool isLine)
    {
        RowLabel(text);
        Button b = new Button(); b.Width = 90; b.Height = 26; b.FlatStyle = FlatStyle.Flat;
        Color start = isLine ? CrosshairOverlay.LineColor : CrosshairOverlay.OutlineColor;
        b.BackColor = start; b.Text = CrosshairOverlay.Hex(start);
        b.ForeColor = (start.GetBrightness() > 0.5f) ? Color.Black : Color.White;
        b.Click += delegate
        {
            using (ColorDialog d = new ColorDialog())
            {
                d.FullOpen = true;
                d.Color = isLine ? CrosshairOverlay.LineColor : CrosshairOverlay.OutlineColor;
                if (d.ShowDialog(this) == DialogResult.OK)
                {
                    Color c = d.Color;
                    if (c.R == 255 && c.G == 0 && c.B == 255) c = Color.FromArgb(254, 0, 255); // magenta is the see-through colour
                    if (isLine) CrosshairOverlay.LineColor = c; else CrosshairOverlay.OutlineColor = c;
                    b.BackColor = c; b.Text = CrosshairOverlay.Hex(c);
                    b.ForeColor = (c.GetBrightness() > 0.5f) ? Color.Black : Color.White;
                    Changed();
                }
            }
        };
        grid.Controls.Add(b);
        return b;
    }
}
"@
}
catch {
    [System.Windows.Forms.MessageBox]::Show("Crosshair failed to start:`n`n" + $_.Exception.Message, "Crosshair") | Out-Null
    exit
}

# ==========================================================
#  CROSSHAIR SETTINGS
# ==========================================================
$Color        = "#00DF00"   # line colour (hex). e.g. #FFFFFF white, #00FF00 green, #FF0000 red, #00FFFF cyan
$LineLength   = 7           # length of each line in pixels
$LineThickness= 3           # thickness of each line (even numbers centre best)
$Gap          = 2           # space between the centre and each line
$ShowLines    = $true       # $true = show the 4 lines, $false = hide them
$ShowDot      = $true      # $true = middle dot, $false = no dot
$DotSize      = 1           # size of the middle dot
$ShowOutline  = $false       # $true = black outline around everything
$OutlineColor = "#000000"
$OutlineSize  = 1

# ==========================================================
#  TWEAK ZONE  (copy from Fortnite: Settings > Controller > Advanced)
# ==========================================================
$TweakEnabled        = $true
$TweakZone           = 15      # your Fortnite Tweak Zone %   (yours: 15)
$TweakSensitivity    = 2.0       # your Fortnite Tweak Sensitivity / Offset   (yours: 2)
$TweakOnlyWhenAiming = $false  # $true if your Tweak Zone is set to "only while aiming" (L2)

$RightStickDeadzone  = 0      # 0 matches Fortnite: Tweak Zone reacts even inside the stick deadzone

# Fine-tuning (only touch these if the movement doesn't feel like Fortnite's)
$PixelsPerSensitivity = 3.85  # how far it moves: at sensitivity 2 it moves up to 7.7 pixels from centre
$TweakCurve           = 1.4   # response curve measured from your logs (1.0 = straight line)
$VerticalScale        = 1.00  # up/down movement compared to left/right (1.00 = same)
$Smoothing            = 40    # how quickly it follows the stick (higher = less lag)
$InvertY              = $false

# Position nudge if it doesn't sit exactly on Fortnite's centre
$OffsetX = 0
$OffsetY = 0

# ==========================================================
#  (no need to edit below here)
# ==========================================================
try {
    [CrosshairOverlay]::LineColor        = [System.Drawing.ColorTranslator]::FromHtml($Color)
    [CrosshairOverlay]::OutlineColor     = [System.Drawing.ColorTranslator]::FromHtml($OutlineColor)
    [CrosshairOverlay]::LineLength       = $LineLength
    [CrosshairOverlay]::LineThickness    = $LineThickness
    [CrosshairOverlay]::Gap              = $Gap
    [CrosshairOverlay]::ShowLines        = $ShowLines
    [CrosshairOverlay]::ShowDot          = $ShowDot
    [CrosshairOverlay]::DotSize          = $DotSize
    [CrosshairOverlay]::ShowOutline      = $ShowOutline
    [CrosshairOverlay]::OutlineSize      = $OutlineSize
    [CrosshairOverlay]::TweakEnabled     = $TweakEnabled
    [CrosshairOverlay]::TweakZone        = $TweakZone
    [CrosshairOverlay]::TweakSensitivity = $TweakSensitivity
    [CrosshairOverlay]::TweakOnlyWhenAiming = $TweakOnlyWhenAiming
    [CrosshairOverlay]::StickDeadzone    = $RightStickDeadzone
    [CrosshairOverlay]::PixelsPerSensitivity = $PixelsPerSensitivity
    [CrosshairOverlay]::Smoothing        = $Smoothing
    [CrosshairOverlay]::VerticalScale    = $VerticalScale
    [CrosshairOverlay]::TweakCurve       = $TweakCurve
    [CrosshairOverlay]::ScriptPath       = $PSCommandPath
    [CrosshairOverlay]::InvertY          = $InvertY
    [CrosshairOverlay]::OffsetX          = $OffsetX
    [CrosshairOverlay]::OffsetY          = $OffsetY

    [CrosshairOverlay]::Init()
    [System.Windows.Forms.Application]::Run((New-Object CrosshairOverlay))
}
catch {
    [System.Windows.Forms.MessageBox]::Show("Crosshair error:`n`n" + $_.Exception.Message, "Crosshair") | Out-Null
}
