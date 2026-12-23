using System;
using System.IO;
using System.Text;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;

// A standard Microsoft WebView2 controller inside CineVault's existing HWND.
// Broadcaster pages retain their normal authentication and protected playback.
class CineVaultTvHost : ApplicationContext {
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr hwnd, out NativeRect rect);
    [StructLayout(LayoutKind.Sequential)] struct NativeRect { public int Left, Top, Right, Bottom; }
    readonly JavaScriptSerializer json = new JavaScriptSerializer();
    readonly Control dispatcher = new Control();
    readonly IntPtr parent;
    readonly string profile;
    readonly bool selfTest;
    readonly Dictionary<string, int> deniedPermissions = new Dictionary<string, int>();
    readonly Dictionary<string, object> channels;
    CoreWebView2Controller controller;
    System.Windows.Forms.Timer parentTimer;
    Rectangle logicalBounds;
    HashSet<string> navigationHosts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    HashSet<string> navigationExactHosts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    bool closing, opened;
    CineVaultTvHost(IntPtr hwnd, string userData, bool testMode) {
        parent = hwnd; profile = userData; selfTest = testMode;
        channels = json.Deserialize<Dictionary<string, object>>(File.ReadAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "channels.json")));
        var handle = dispatcher.Handle;
        SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
        dispatcher.BeginInvoke(new Action(async delegate { await Initialize(); }));
    }
    void Send(object value) { try { Console.WriteLine(json.Serialize(value)); Console.Out.Flush(); } catch { Shutdown(); } }
    async Task Initialize() {
        try {
            if (!IsWindow(parent)) throw new InvalidOperationException("parent_window");
            var options = new CoreWebView2EnvironmentOptions();
            options.AdditionalBrowserArguments = "--disk-cache-size=33554432";
            var environment = await CoreWebView2Environment.CreateAsync(null, profile, options);
            controller = await environment.CreateCoreWebView2ControllerAsync(parent);
            controller.IsVisible = false;
            var web = controller.CoreWebView2;
            web.Settings.AreDevToolsEnabled = false;
            web.Settings.AreDefaultContextMenusEnabled = false;
            web.Settings.IsPasswordAutosaveEnabled = false;
            web.Settings.IsGeneralAutofillEnabled = false;
            web.PermissionRequested += (s, e) => {
                if (selfTest) {
                    string kind = e.PermissionKind.ToString();
                    int count; deniedPermissions.TryGetValue(kind, out count); deniedPermissions[kind] = count + 1;
                }
                e.State = CoreWebView2PermissionState.Deny;
            };
            web.DownloadStarting += (s, e) => { e.Cancel = true; };
            web.NavigationStarting += (s, e) => { if (!Allowed(e.Uri)) { e.Cancel = true; Send(new { type = "blocked_navigation" }); } };
            web.NewWindowRequested += (s, e) => { e.Handled = true; if (Allowed(e.Uri)) web.Navigate(e.Uri); };
            web.NavigationCompleted += (s, e) => Send(new { type = "navigation", ok = e.IsSuccess, code = e.WebErrorStatus.ToString() });
            web.ProcessFailed += (s, e) => Send(new { type = "error", error = "webview_process_failed" });
            web.ContainsFullScreenElementChanged += (s, e) => Send(new { type = "fullscreen", active = web.ContainsFullScreenElement });
            controller.AcceleratorKeyPressed += (s, e) => { if (e.VirtualKey == 27 && e.KeyEventKind == CoreWebView2KeyEventKind.KeyDown && !web.ContainsFullScreenElement) { e.Handled = true; Send(new { type = "close_requested" }); } };
            parentTimer = new System.Windows.Forms.Timer();
            parentTimer.Interval = 300;
            parentTimer.Tick += (s, e) => { if (!IsWindow(parent)) Shutdown(); else if (opened) { controller.IsVisible = !IsIconic(parent); Resize(); } };
            parentTimer.Start();
            Send(new { type = "ready", ok = true, runtime = environment.BrowserVersionString });
            var thread = new Thread(ReadCommands); thread.IsBackground = true; thread.Start();
        } catch (Exception error) { Send(new { type = "error", error = error.GetType().Name }); Shutdown(); }
    }
    bool Allowed(string value) {
        if (value == "about:blank") return true;
        Uri uri;
        if (!Uri.TryCreate(value, UriKind.Absolute, out uri) || uri.Scheme != "https" || uri.UserInfo.Length != 0) return false;
        foreach (var host in navigationHosts) {
            if (uri.Host.Equals(host, StringComparison.OrdinalIgnoreCase)) return true;
            if (!navigationExactHosts.Contains(host) && uri.Host.EndsWith("." + host, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }
    void ReadCommands() {
        try {
            string line;
            while ((line = Console.ReadLine()) != null) {
                if (line.Length > 16384) break;
                var command = json.Deserialize<Dictionary<string, object>>(line);
                dispatcher.BeginInvoke(new Action(delegate { Handle(command); }));
            }
        } catch { }
        try { dispatcher.BeginInvoke(new Action(Shutdown)); } catch { }
    }
    async void Handle(Dictionary<string, object> command) {
        object value; int request = command.TryGetValue("requestId", out value) ? Convert.ToInt32(value) : 0;
        try {
            string action = Convert.ToString(command["cmd"]);
            if (action == "close") { Send(new { requestId = request, ok = true }); Shutdown(); return; }
            if (action == "diagnostic") {
                if (!selfTest) throw new InvalidOperationException("unknown_command");
                object playValue;
                bool play = command.TryGetValue("play", out playValue) && playValue is bool && (bool)playValue;
                // Fixed script only: no caller-supplied JS, URL, selector, page text, cookies or licences.
                string script = @"(() => {
                    const videos = Array.from(document.querySelectorAll('video'));
                    const video = videos.find(v => v.readyState > 0) || videos[0];
                    PLAY_ACTION
                    return {video: video ? {t: Number.isFinite(video.currentTime) ? video.currentTime : 0,
                        paused: video.paused, readyState: video.readyState,
                        error: video.error ? video.error.code : null,
                        protectedMedia: video.mediaKeys != null} : null,
                        videoCount: videos.length,
                        challenge: /just a moment|cloudflare|access denied/i.test(document.title)};
                })()";
                script = script.Replace("PLAY_ACTION", play ? @"
                    const button = document.querySelector('.vjs-big-play-button');
                    if (button) button.click();
                    if (video) { video.muted = true; const result = video.play(); if (result) result.catch(() => {}); }
                " : "");
                var videoState = json.DeserializeObject(await controller.CoreWebView2.ExecuteScriptAsync(script));
                NativeRect client; GetClientRect(parent, out client);
                Rectangle bounds = controller.Bounds;
                Send(new { requestId = request, ok = true, diagnostic = videoState,
                    parentBounds = new { valid = IsWindow(parent), minimized = IsIconic(parent),
                        dpi = GetDpiForWindow(parent), parentMatches = controller.ParentWindow == parent,
                        client = new { x = client.Left, y = client.Top, width = client.Right - client.Left, height = client.Bottom - client.Top },
                        controller = new { x = bounds.X, y = bounds.Y, width = bounds.Width, height = bounds.Height } },
                    deniedPermissions = new Dictionary<string, int>(deniedPermissions) });
                return;
            }
            if (action == "open") {
                string id = Convert.ToString(command["id"]);
                if (!channels.ContainsKey(id)) throw new InvalidOperationException("unknown_channel");
                var channel = (Dictionary<string, object>)channels[id];
                navigationHosts.Clear();
                navigationExactHosts.Clear();
                foreach (object host in (System.Collections.IEnumerable)channel["hosts"]) navigationHosts.Add(Convert.ToString(host));
                object exactHosts;
                if (channel.TryGetValue("exactHosts", out exactHosts)) foreach (object host in (System.Collections.IEnumerable)exactHosts) navigationExactHosts.Add(Convert.ToString(host));
                string url = Convert.ToString(channel["url"]);
                if (!Allowed(url)) throw new InvalidOperationException("invalid_target");
                SetBounds((Dictionary<string, object>)command["rect"]);
                opened = true; controller.IsVisible = !IsIconic(parent); controller.CoreWebView2.Navigate(url);
            } else if (action == "rect") { SetBounds((Dictionary<string, object>)command["rect"]); }
            else if (action == "hide") { opened = false; controller.IsVisible = false; }
            else throw new InvalidOperationException("unknown_command");
            Send(new { requestId = request, ok = true });
        } catch (Exception error) { Send(new { requestId = request, ok = false, error = error.Message.Length < 80 ? error.Message : error.GetType().Name }); }
    }
    void SetBounds(Dictionary<string, object> rect) {
        logicalBounds = new Rectangle(Convert.ToInt32(rect["x"]), Convert.ToInt32(rect["y"]), Convert.ToInt32(rect["width"]), Convert.ToInt32(rect["height"]));
        Resize();
    }
    void Resize() {
        if (controller == null) return;
        uint dpi = GetDpiForWindow(parent); double scale = dpi > 0 ? dpi / 96.0 : 1;
        NativeRect client; if (!GetClientRect(parent, out client)) return;
        int x = Math.Max(0, (int)Math.Round(logicalBounds.X * scale)), y = Math.Max(0, (int)Math.Round(logicalBounds.Y * scale));
        int width = Math.Max(0, Math.Min(client.Right - x, (int)Math.Round(logicalBounds.Width * scale)));
        int height = Math.Max(0, Math.Min(client.Bottom - y, (int)Math.Round(logicalBounds.Height * scale)));
        controller.Bounds = new Rectangle(x, y, width, height);
        controller.NotifyParentWindowPositionChanged();
    }
    void Shutdown() {
        if (closing) return; closing = true;
        if (parentTimer != null) parentTimer.Stop();
        try { if (controller != null) { controller.IsVisible = false; controller.Close(); } } catch { }
        dispatcher.Dispose(); ExitThread();
    }
    [STAThread] static void Main(string[] args) {
        Console.InputEncoding = Encoding.UTF8; Console.OutputEncoding = new UTF8Encoding(false);
        bool testMode = args.Length == 3 && args[2] == "--self-test";
        if (args.Length != 2 && !testMode) return;
        try {
            SetProcessDpiAwarenessContext(new IntPtr(-4));
            Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new CineVaultTvHost(new IntPtr(long.Parse(args[0])), Path.GetFullPath(args[1]), testMode));
        } catch { Console.WriteLine("{\"type\":\"error\",\"error\":\"host_start_failed\"}"); }
    }
}
