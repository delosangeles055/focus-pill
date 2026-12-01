// Focus.exe - runs focus.ps1 inside its own process, so Windows shows
// "Focus" with its own icon in the taskbar instead of PowerShell.
using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;

[assembly: AssemblyTitle("Focus")]
[assembly: AssemblyProduct("Focus")]
[assembly: AssemblyDescription("Focus - one step at a time")]
[assembly: AssemblyVersion("1.0.0.0")]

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
