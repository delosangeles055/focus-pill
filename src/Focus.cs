// Focus.exe - runs focus.ps1 inside its own process, so Windows shows
// "Focus" with its own icon in the taskbar instead of PowerShell.
using System;
using System.Collections.Generic;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;

[assembly: AssemblyTitle("Focus")]
[assembly: AssemblyProduct("Focus")]
[assembly: AssemblyDescription("Focus - one step at a time")]
[assembly: AssemblyVersion("1.0.0.0")]

// Keeps the pill (and detached small pills) on top: whenever another window comes to the front,
// the registered windows are put back to HWND_TOPMOST without taking focus.
// focus.ps1 uses this class when it runs inside Focus.exe; run on its own, it compiles the same code with Add-Type.
public static class FocusTop
{
    delegate void WinEventProc(IntPtr hook, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time);
    [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint evMin, uint evMax, IntPtr mod, WinEventProc proc, uint pid, uint tid, uint flags);
    [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr hook);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    static readonly List<IntPtr> wins = new List<IntPtr>();
    static WinEventProc proc;   // kept in a field so it is never garbage-collected
    static IntPtr hook = IntPtr.Zero;
    public static bool Paused;
    [DllImport("user32.dll", EntryPoint = "GetWindowLong")] static extern int GetWindowLong32(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint = "SetWindowLong")] static extern int SetWindowLong32(IntPtr h, int i, int v);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtr")] static extern IntPtr GetWindowLongPtr64(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtr")] static extern IntPtr SetWindowLongPtr64(IntPtr h, int i, IntPtr v);
    // WS_EX_NOACTIVATE: clicking or dragging the window doesn't take focus from the app underneath (games, full-screen apps)
    public static void NoActivate(IntPtr h)
    {
        const int GWL_EXSTYLE = -20; const long WS_EX_NOACTIVATE = 0x08000000;
        if (IntPtr.Size == 8) SetWindowLongPtr64(h, GWL_EXSTYLE, new IntPtr(GetWindowLongPtr64(h, GWL_EXSTYLE).ToInt64() | WS_EX_NOACTIVATE));
        else SetWindowLong32(h, GWL_EXSTYLE, (int)(GetWindowLong32(h, GWL_EXSTYLE) | WS_EX_NOACTIVATE));
    }
    // Since the pill never takes focus, its menus can't see clicks outside them; focus.ps1 polls this instead.
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    public static bool ButtonDown()
    {
        return (GetAsyncKeyState(1) & 0x8000) != 0 || (GetAsyncKeyState(2) & 0x8000) != 0 || (GetAsyncKeyState(4) & 0x8000) != 0;
    }
    // true if the mouse is over one of this app's menu popups (any window of ours except the pills and the launcher)
    public static bool OverOwnPopup(IntPtr launcher)
    {
        POINT p; if (!GetCursorPos(out p)) return false;
        IntPtr h = GetAncestor(WindowFromPoint(p), 2);   // GA_ROOT
        if (h == IntPtr.Zero || h == launcher || wins.Contains(h)) return false;
        uint pid; GetWindowThreadProcessId(h, out pid);
        return pid == selfPid;
    }
    static readonly uint selfPid = (uint)System.Diagnostics.Process.GetCurrentProcess().Id;
    public static bool KeyDown(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
    // only the pill and the detached small pills are registered here, never the launcher
    public static void Add(IntPtr h) { if (h != IntPtr.Zero && !wins.Contains(h)) { wins.Add(h); NoActivate(h); } }
    public static void Remove(IntPtr h) { wins.Remove(h); }
    public static void Start()
    {
        if (hook != IntPtr.Zero) return;
        proc = OnEvent;
        hook = SetWinEventHook(3, 3, IntPtr.Zero, proc, 0, 0, 0);   // EVENT_SYSTEM_FOREGROUND, out of context
    }
    public static void Stop() { if (hook != IntPtr.Zero) { UnhookWinEvent(hook); hook = IntPtr.Zero; } }
    static void OnEvent(IntPtr hk, uint ev, IntPtr hwnd, int o, int c, uint t, uint tm)
    {
        if (wins.Contains(hwnd)) return;   // one of ours came to the front: nothing to fix
        Raise();
    }
    public static void Raise()
    {
        if (Paused) return;
        foreach (IntPtr h in wins.ToArray())
            if (IsWindowVisible(h))   // HWND_TOPMOST; NOSIZE | NOMOVE | NOACTIVATE | NOOWNERZORDER
                SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0200);
    }
}

static class Program
{
    [STAThread]
    static int Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        string script = Path.Combine(dir, "focus.ps1");
        try
        {
            InitialSessionState iss = InitialSessionState.CreateDefault();
            iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.ApartmentState = ApartmentState.STA;
                rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                rs.Open();
                rs.SessionStateProxy.SetVariable("FocusDir", dir);
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    ps.AddScript(File.ReadAllText(script));
                    ps.Invoke();
                    if (ps.HadErrors)
                    {
                        // non-terminating errors don't throw, so write them out too
                        var sb = new System.Text.StringBuilder();
                        foreach (ErrorRecord er in ps.Streams.Error)
                        {
                            sb.Append("[" + DateTime.Now + "] " + er);
                            if (er.InvocationInfo != null) sb.Append(Environment.NewLine + er.InvocationInfo.PositionMessage);
                            sb.Append(Environment.NewLine);
                        }
                        try { File.AppendAllText(Path.Combine(dir, "error.log"), sb.ToString()); } catch { }
                    }
                }
            }
        }
        catch (Exception ex)
        {
            try { File.AppendAllText(Path.Combine(dir, "error.log"), "[" + DateTime.Now + "] " + ex + Environment.NewLine); } catch { }
            return 1;
        }
        return 0;
    }
}
