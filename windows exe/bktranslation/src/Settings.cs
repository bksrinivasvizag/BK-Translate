using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace XlationEncoder
{
    sealed class OutputSettings
    {
        public bool Enabled;
        public string Host = "";
        public int Port = 20203;
    }

    /// <summary>All user settings. Stored as simple "key = value" lines.</summary>
    sealed class Settings
    {
        public static readonly string[] OutputNames = { "Multicast", "Server 1", "Server 2", "Server 3" };

        public string MicId = "";              // "" = Windows default microphone, "tone" = test tone, else device id
        public string MicName = "";
        public OutputSettings[] Outputs = new OutputSettings[4];
        public string MulticastAdapter = "";   // "" = automatic, otherwise a local IPv4 address
        public int Ttl = 16;
        public int BitrateKbps = 96;
        public decimal GainDb = 3;
        public bool Limiter = true;
        public bool AutoStart;                 // start streaming when the app opens
        public bool AutoListen;                // start listening when the app opens
        public bool KeepInTray = true;         // closing the window keeps the app running in the tray

        public string ListenAddress = "239.100.0.1";
        public int ListenPort = 20203;
        public string ListenDeviceId = "";     // "" = Windows default speakers
        public string ListenDeviceName = "";
        public int ListenVolume = 80;          // percent

        /// <summary>Same destinations and audio settings as the Raspberry Pi (14 Nov 2026).</summary>
        public static Settings Defaults()
        {
            var s = new Settings();
            s.Outputs[0] = new OutputSettings { Enabled = true, Host = "239.100.0.1", Port = 20203 };
            s.Outputs[1] = new OutputSettings { Enabled = true, Host = "172.16.0.99", Port = 20203 };
            s.Outputs[2] = new OutputSettings { Enabled = true, Host = "tl.brahmakumaris.com", Port = 20203 };
            s.Outputs[3] = new OutputSettings { Enabled = true, Host = "tl2.brahmakumaris.com", Port = 20203 };
            return s;
        }

        public static string DefaultPath
        {
            get
            {
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                    "bktranslation", "settings.ini");
            }
        }

        public static Settings Load(string path)
        {
            var s = Defaults();
            if (!File.Exists(path)) return s;
            var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string raw in File.ReadAllLines(path, Encoding.UTF8))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line[0] == '#' || line[0] == ';') continue;
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                d[line.Substring(0, eq).Trim()] = line.Substring(eq + 1).Trim();
            }
            s.MicId = Get(d, "mic.id", s.MicId);
            s.MicName = Get(d, "mic.name", s.MicName);
            for (int i = 0; i < 4; i++)
            {
                string k = "out" + (i + 1) + ".";
                s.Outputs[i].Enabled = GetBool(d, k + "enabled", s.Outputs[i].Enabled);
                s.Outputs[i].Host = Get(d, k + "host", s.Outputs[i].Host);
                s.Outputs[i].Port = GetInt(d, k + "port", s.Outputs[i].Port, 1, 65534);
            }
            s.MulticastAdapter = Get(d, "multicast.adapter", s.MulticastAdapter);
            s.Ttl = GetInt(d, "multicast.ttl", s.Ttl, 1, 255);
            s.BitrateKbps = GetInt(d, "audio.bitrate_kbps", s.BitrateKbps, 16, 256);
            decimal g;
            if (d.ContainsKey("audio.gain_db") && decimal.TryParse(d["audio.gain_db"], NumberStyles.Number, CultureInfo.InvariantCulture, out g))
                s.GainDb = Math.Max(-20m, Math.Min(20m, g));
            s.Limiter = GetBool(d, "audio.limiter", s.Limiter);
            s.AutoStart = GetBool(d, "app.autostart", s.AutoStart);
            s.AutoListen = GetBool(d, "app.autolisten", s.AutoListen);
            s.KeepInTray = GetBool(d, "app.keep_in_tray", s.KeepInTray);
            s.ListenAddress = Get(d, "listen.address", s.ListenAddress);
            s.ListenPort = GetInt(d, "listen.port", s.ListenPort, 1, 65535);
            s.ListenDeviceId = Get(d, "listen.device.id", s.ListenDeviceId);
            s.ListenDeviceName = Get(d, "listen.device.name", s.ListenDeviceName);
            s.ListenVolume = GetInt(d, "listen.volume", s.ListenVolume, 0, 100);
            return s;
        }

        public void Save(string path)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            var sb = new StringBuilder();
            sb.AppendLine("# bktranslation settings. Edit in the app, or here while the app is closed.");
            sb.AppendLine("mic.id = " + MicId);
            sb.AppendLine("mic.name = " + MicName);
            for (int i = 0; i < 4; i++)
            {
                string k = "out" + (i + 1) + ".";
                sb.AppendLine("# " + OutputNames[i]);
                sb.AppendLine(k + "enabled = " + (Outputs[i].Enabled ? "true" : "false"));
                sb.AppendLine(k + "host = " + Outputs[i].Host);
                sb.AppendLine(k + "port = " + Outputs[i].Port.ToString(CultureInfo.InvariantCulture));
            }
            sb.AppendLine("multicast.adapter = " + MulticastAdapter);
            sb.AppendLine("multicast.ttl = " + Ttl.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("audio.bitrate_kbps = " + BitrateKbps.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("audio.gain_db = " + GainDb.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("audio.limiter = " + (Limiter ? "true" : "false"));
            sb.AppendLine("app.autostart = " + (AutoStart ? "true" : "false"));
            sb.AppendLine("app.autolisten = " + (AutoListen ? "true" : "false"));
            sb.AppendLine("app.keep_in_tray = " + (KeepInTray ? "true" : "false"));
            sb.AppendLine("# Listen on this PC");
            sb.AppendLine("listen.address = " + ListenAddress);
            sb.AppendLine("listen.port = " + ListenPort.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("listen.device.id = " + ListenDeviceId);
            sb.AppendLine("listen.device.name = " + ListenDeviceName);
            sb.AppendLine("listen.volume = " + ListenVolume.ToString(CultureInfo.InvariantCulture));
            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(false));
        }

        static string Get(Dictionary<string, string> d, string key, string def)
        {
            string v;
            return d.TryGetValue(key, out v) ? v : def;
        }

        static bool GetBool(Dictionary<string, string> d, string key, bool def)
        {
            string v;
            if (!d.TryGetValue(key, out v)) return def;
            v = v.ToLowerInvariant();
            if (v == "true" || v == "1" || v == "yes" || v == "on") return true;
            if (v == "false" || v == "0" || v == "no" || v == "off") return false;
            return def;
        }

        static int GetInt(Dictionary<string, string> d, string key, int def, int min, int max)
        {
            string v; int n;
            if (!d.TryGetValue(key, out v) || !int.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out n)) return def;
            return Math.Max(min, Math.Min(max, n));
        }
    }
}
