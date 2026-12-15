using System;
using System.IO;
using System.Reflection;
using System.Text;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Microsoft.PowerShell;

class CacheSluiceHost {
    static string LoadResource(string name) {
        Assembly asm = Assembly.GetExecutingAssembly();
        using (Stream s = asm.GetManifestResourceStream(name)) {
            if (s == null) { throw new Exception("missing embedded resource: " + name); }
            using (StreamReader r = new StreamReader(s, Encoding.UTF8)) {
                return r.ReadToEnd();
            }
        }
    }

    static string CreateWorkDir() {
        string[] bases = new string[] {
            Path.GetTempPath(),
            Environment.GetEnvironmentVariable("TEMP"),
            Environment.GetEnvironmentVariable("TMP"),
            Environment.GetEnvironmentVariable("LOCALAPPDATA") == null ? null : Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA"), "Temp"),
            Environment.CurrentDirectory,
            Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location)
        };
        foreach (string b in bases) {
            if (string.IsNullOrEmpty(b)) { continue; }
            try {
                string d = Path.Combine(b, "CacheSluice-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(d);
                return d;
            } catch { }
        }
        throw new Exception("no writable temp directory");
    }

    static int Main(string[] args) {
        string temp = null;
        bool cursorHidden = false;
        try {
            try {
                AppContext.SetSwitch("Switch.System.IO.UseLegacyPathHandling", false);
                AppContext.SetSwitch("Switch.System.IO.BlockLongPaths", false);
            } catch { }
            temp = CreateWorkDir();
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            try { Console.Title = "CacheSluice - C盘缓存清理"; } catch { }
            try { Console.CursorVisible = false; cursorHidden = true; } catch { }

            Directory.CreateDirectory(Path.Combine(temp, "config"));
            File.WriteAllText(Path.Combine(temp, "config", "rules.json"), LoadResource("rules.json"), new UTF8Encoding(false));
            File.WriteAllText(Path.Combine(temp, "config", "guidance.json"), LoadResource("guidance.json"), new UTF8Encoding(false));
            string script = LoadResource("CacheSluiceMenu.ps1");

            try { if (!Console.IsOutputRedirected) { Console.Clear(); } } catch { }

            InitialSessionState iss = InitialSessionState.CreateDefault();
            try { iss.ExecutionPolicy = ExecutionPolicy.Bypass; } catch { }

            using (Runspace rs = RunspaceFactory.CreateRunspace(iss)) {
                rs.Open();
                using (PowerShell ps = PowerShell.Create()) {
                    ps.Runspace = rs;
                    ps.AddScript(script);
                    ps.AddArgument(temp);
                    var results = ps.Invoke();
                    foreach (var o in results) {
                        if (o != null) { Console.WriteLine(o.ToString()); }
                    }
                    if (ps.HadErrors) {
                        foreach (var e in ps.Streams.Error) {
                            Console.Error.WriteLine("CacheSluice error: " + e.ToString());
                        }
                        return 2;
                    }
                }
            }
            return 0;
        } catch (Exception ex) {
            try { Console.Error.WriteLine("CacheSluice 无法启动: " + ex.Message); } catch { }
            return 2;
        } finally {
            if (cursorHidden) { try { Console.CursorVisible = true; } catch { } }
            try { if (temp != null && Directory.Exists(temp)) { Directory.Delete(temp, true); } } catch { }
        }
    }
}
