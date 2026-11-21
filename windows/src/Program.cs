using System;
using System.IO;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("bktranslation")]
[assembly: AssemblyDescription("Streams a microphone as RTP/Opus to a multicast address and up to three servers, and plays a stream on this PC")]
[assembly: AssemblyProduct("bktranslation")]
[assembly: AssemblyCopyright("Opus codec: Concentus (BSD license)")]
[assembly: AssemblyVersion("1.1.0.0")]
[assembly: AssemblyFileVersion("1.1.0.0")]

namespace XlationEncoder
{
    /// <summary>Command-line options (all optional).</summary>
    sealed class Options
    {
        public string ConfigPath;      // --config <file>      use this settings file instead of %APPDATA%
        public bool Background;        // --background         start hidden in the system tray (used by "Start with Windows")
        public bool AutoStart;         // --autostart          start streaming when the app opens
        public bool AutoListen;        // --listen             start listening when the app opens
        public int ExitAfterSeconds;   // --exit-after <sec>   stop and close after this many seconds
        public string ScreenshotPath;  // --screenshot <png>   save a picture of the window after 4 seconds
        public string LogPath;         // --log <file>         also write the log (plus 5-second stats) to a file
        public string RunKey;          // --run-key <subkey>   (testing) registry key used instead of ...\CurrentVersion\Run
        public string SetStartup;      // --set-startup on|off (testing) tick or untick "Start with Windows"

        public static Options Parse(string[] args)
        {
            var o = new Options();
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i].ToLowerInvariant();
                string next = i + 1 < args.Length ? args[i + 1] : null;
                switch (a)
                {
                    case "--config": o.ConfigPath = next; i++; break;
                    case "--background": o.Background = true; break;
                    case "--autostart": o.AutoStart = true; break;
                    case "--listen": o.AutoListen = true; break;
                    case "--exit-after": int.TryParse(next, out o.ExitAfterSeconds); i++; break;
                    case "--screenshot": o.ScreenshotPath = next; i++; break;
                    case "--log": o.LogPath = next; i++; break;
                    case "--run-key": o.RunKey = next; i++; break;
                    case "--set-startup": o.SetStartup = next; i++; break;
                }
            }
            return o;
        }
    }

    static class Program
    {
        public const string AppName = "bktranslation";

        [STAThread]
        static int Main(string[] args)
        {
            // The Opus codec (Concentus.dll) is embedded in the exe; load it from there.
            AppDomain.CurrentDomain.AssemblyResolve += ResolveEmbedded;
            return Run(args);
        }

        static Assembly ResolveEmbedded(object sender, ResolveEventArgs e)
        {
            if (!string.Equals(new AssemblyName(e.Name).Name, "Concentus", StringComparison.OrdinalIgnoreCase)) return null;
            using (Stream s = typeof(Program).Assembly.GetManifestResourceStream("Concentus.dll"))
            {
                if (s == null) return null;
                var ms = new MemoryStream();
                s.CopyTo(ms);
                return Assembly.Load(ms.ToArray());
            }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        static int Run(string[] args)
        {
            Options opts = Options.Parse(args);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.ThreadException += (s, e) => ShowError(e.Exception);
            AppDomain.CurrentDomain.UnhandledException += (s, e) => ShowError(e.ExceptionObject as Exception);

            bool firstInstance;
            using (var mutex = new Mutex(true, @"Local\" + AppName, out firstInstance))
            {
                if (!firstInstance)
                {
                    // Already running (maybe hidden in the tray): ask it to show its window.
                    try
                    {
                        using (var ev = EventWaitHandle.OpenExisting(@"Local\" + AppName + ".show")) ev.Set();
                    }
                    catch
                    {
                        MessageBox.Show(AppName + " is already running on this PC.\r\n\r\nLook for its icon in the system tray.",
                            AppName, MessageBoxButtons.OK, MessageBoxIcon.Information);
                    }
                    return 1;
                }
                using (var showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\" + AppName + ".show"))
                {
                    Application.Run(new MainForm(opts, showEvent));
                }
            }
            return 0;
        }

        static void ShowError(Exception ex)
        {
            MessageBox.Show("Unexpected error:\r\n\r\n" + (ex == null ? "unknown" : ex.ToString()),
                AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
