using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using Timer = System.Windows.Forms.Timer;

namespace XlationEncoder
{
    sealed class AdapterItem
    {
        public string Ip;
        public string Text;
        public override string ToString() { return Text; }
    }

    sealed class MainForm : Form
    {
        const string AppName = Program.AppName;
        const string DefaultRunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        static readonly int[] Bitrates = { 32, 48, 64, 96, 128, 160 };
        static readonly Color Muted = Color.FromArgb(96, 96, 96);
        static readonly Color Good = Color.FromArgb(26, 127, 55);
        static readonly Color Warn = Color.FromArgb(154, 103, 0);
        static readonly Color Bad = Color.FromArgb(207, 34, 46);

        readonly Options opts;
        readonly string settingsPath, runKeyPath;
        readonly EventWaitHandle showEvent;
        RegisteredWaitHandle showWait;
        readonly StreamEngine engine = new StreamEngine();
        readonly StreamListener listener = new StreamListener();
        readonly object logFileLock = new object();
        readonly ToolTip tips = new ToolTip();
        Settings settings;

        // send
        ComboBox micBox; Button refreshBtn; LevelMeter meter; Label levelLabel, micStatusLabel;
        readonly CheckBox[] outOn = new CheckBox[4];
        readonly TextBox[] outHost = new TextBox[4];
        readonly NumericUpDown[] outPort = new NumericUpDown[4];
        readonly Label[] outStatus = new Label[4];
        ComboBox adapterBox; NumericUpDown ttlBox;
        ComboBox bitrateBox; NumericUpDown gainBox; CheckBox limiterBox;
        Button startBtn; Label stateLabel; TextBox logBox;
        // listen
        TextBox listenAddr; NumericUpDown listenPort; ComboBox speakerBox; TrackBar volumeBar;
        LevelMeter listenMeter; Label listenStatus; Button listenBtn;
        // startup / background
        CheckBox startupBox, trayBox, autoStreamBox, autoListenBox;
        NotifyIcon tray; ToolStripMenuItem miStream, miListen;

        Timer uiTimer, listenRetryTimer;
        float shownDb = -100f, listenDb = -100f;
        bool startHidden, startupDone, exiting, closeWithoutAsking, trayTipShown, loadingUi;
        int logLines;

        public MainForm(Options o, EventWaitHandle showEvent)
        {
            opts = o;
            this.showEvent = showEvent;
            startHidden = o.Background;
            settingsPath = string.IsNullOrEmpty(o.ConfigPath) ? Settings.DefaultPath : Path.GetFullPath(o.ConfigPath);
            runKeyPath = string.IsNullOrEmpty(o.RunKey) ? DefaultRunKey : o.RunKey;
            try { settings = Settings.Load(settingsPath); }
            catch { settings = Settings.Defaults(); }
            BuildUi();
            BuildTray();
            engine.VerboseStats = listener.VerboseStats = !string.IsNullOrEmpty(o.LogPath);
            engine.Log += OnEngineLog;
            listener.Log += OnEngineLog;
            ApplySettingsToUi();
            uiTimer = new Timer { Interval = 200 };
            uiTimer.Tick += (s, e) => RefreshStatus();
            uiTimer.Start();
            if (showEvent != null)
                showWait = ThreadPool.RegisterWaitForSingleObject(showEvent, (st, timedOut) =>
                {
                    try { if (IsHandleCreated) BeginInvoke((Action)ShowFromTray); } catch { }
                }, null, Timeout.Infinite, false);
        }

        // ------------------------------------------------------------------ layout

        void BuildUi()
        {
            SuspendLayout();
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Font = new Font("Segoe UI", 9F);
            Text = AppName;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(700, 680);
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            // Microphone
            var gbMic = Group("Microphone (send)", 12, 6, 676, 100);
            micBox = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(14, 22), Size = new Size(560, 23) };
            gbMic.Controls.Add(micBox);
            refreshBtn = new Button { Text = "Refresh", Location = new Point(582, 21), Size = new Size(80, 25) };
            refreshBtn.Click += (s, e) => { settings = ReadUi(); LoadDevices(); LoadSpeakers(); };
            tips.SetToolTip(refreshBtn, "Reload the lists of microphones and speakers");
            gbMic.Controls.Add(refreshBtn);
            meter = new LevelMeter { Location = new Point(14, 54), Size = new Size(560, 16) };
            gbMic.Controls.Add(meter);
            levelLabel = AddLabel(gbMic, "", 582, 53, 80);
            micStatusLabel = AddLabel(gbMic, "Not streaming", 14, 76, 648);
            micStatusLabel.ForeColor = Muted;
            micStatusLabel.AutoEllipsis = true;

            // Outputs
            var gbOut = Group("Outputs (send)", 12, 110, 676, 190);
            AddLabel(gbOut, "On", 12, 20).ForeColor = Muted;
            AddLabel(gbOut, "Host or IP (multicast OK)", 120, 20).ForeColor = Muted;
            AddLabel(gbOut, "Port", 330, 20).ForeColor = Muted;
            AddLabel(gbOut, "Status", 410, 20).ForeColor = Muted;
            for (int i = 0; i < 4; i++)
            {
                int y = 40 + i * 28;
                outOn[i] = new CheckBox { Location = new Point(16, y + 4), Size = new Size(18, 18) };
                gbOut.Controls.Add(outOn[i]);
                AddLabel(gbOut, Settings.OutputNames[i], 40, y + 4, 78);
                outHost[i] = new TextBox { Location = new Point(120, y), Size = new Size(200, 23) };
                gbOut.Controls.Add(outHost[i]);
                outPort[i] = new NumericUpDown { Location = new Point(330, y), Size = new Size(70, 23), Minimum = 1, Maximum = 65534, Value = 20203 };
                gbOut.Controls.Add(outPort[i]);
                outStatus[i] = AddLabel(gbOut, "", 410, y + 4, 256);
                outStatus[i].AutoEllipsis = true;
            }
            AddLabel(gbOut, "Multicast network:", 14, 159);
            adapterBox = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(130, 156), Size = new Size(320, 23) };
            tips.SetToolTip(adapterBox, "Network adapter used for multicast, for sending and for listening");
            gbOut.Controls.Add(adapterBox);
            AddLabel(gbOut, "TTL", 462, 159);
            ttlBox = new NumericUpDown { Location = new Point(492, 156), Size = new Size(56, 23), Minimum = 1, Maximum = 255, Value = 16 };
            gbOut.Controls.Add(ttlBox);

            // Audio
            var gbAudio = Group("Audio (send)", 12, 304, 676, 52);
            AddLabel(gbAudio, "Bitrate", 14, 23);
            bitrateBox = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(66, 20), Size = new Size(100, 23) };
            foreach (int b in Bitrates) bitrateBox.Items.Add(b + " kbit/s");
            gbAudio.Controls.Add(bitrateBox);
            AddLabel(gbAudio, "Gain", 188, 23);
            gainBox = new NumericUpDown { Location = new Point(224, 20), Size = new Size(60, 23), Minimum = -20, Maximum = 20, DecimalPlaces = 1, Increment = 1 };
            gbAudio.Controls.Add(gainBox);
            AddLabel(gbAudio, "dB", 288, 23);
            limiterBox = new CheckBox { Text = "Limiter (loud, even speech, like the Pi)", Location = new Point(330, 21), Size = new Size(330, 20) };
            gbAudio.Controls.Add(limiterBox);

            // Listen
            var gbListen = Group("Listen on this PC", 12, 360, 676, 84);
            AddLabel(gbListen, "Address", 14, 23);
            listenAddr = new TextBox { Location = new Point(68, 20), Size = new Size(110, 23) };
            tips.SetToolTip(listenAddr, "Multicast address to listen to, e.g. 239.100.0.1. Leave empty for audio sent straight to this PC.");
            gbListen.Controls.Add(listenAddr);
            AddLabel(gbListen, "Port", 188, 23);
            listenPort = new NumericUpDown { Location = new Point(222, 20), Size = new Size(70, 23), Minimum = 1, Maximum = 65535, Value = 20203 };
            gbListen.Controls.Add(listenPort);
            AddLabel(gbListen, "Play on", 304, 23);
            speakerBox = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(356, 20), Size = new Size(182, 23), DropDownWidth = 360 };
            gbListen.Controls.Add(speakerBox);
            listenBtn = new Button { Text = "Start listening", Location = new Point(546, 18), Size = new Size(116, 27) };
            listenBtn.Click += (s, e) => ListenStartStop();
            tips.SetToolTip(listenBtn, "Use headphones if this PC's microphone is streaming, to avoid echo");
            gbListen.Controls.Add(listenBtn);
            AddLabel(gbListen, "Volume", 14, 55);
            volumeBar = new TrackBar { Location = new Point(64, 50), Size = new Size(120, 26), AutoSize = false, Minimum = 0, Maximum = 100, TickStyle = TickStyle.None, Value = 80 };
            volumeBar.ValueChanged += (s, e) => { listener.Volume = volumeBar.Value / 100f; tips.SetToolTip(volumeBar, volumeBar.Value + " %"); };
            gbListen.Controls.Add(volumeBar);
            listenMeter = new LevelMeter { Location = new Point(192, 55), Size = new Size(140, 14) };
            gbListen.Controls.Add(listenMeter);
            listenStatus = AddLabel(gbListen, "Not listening", 342, 54, 320);
            listenStatus.ForeColor = Muted;
            listenStatus.AutoEllipsis = true;

            // Startup and background
            var gbApp = Group("Startup and background", 12, 448, 676, 66);
            startupBox = new CheckBox { Text = "Start with Windows (in the system tray)", Location = new Point(16, 20), Size = new Size(320, 20) };
            startupBox.CheckedChanged += (s, e) => OnStartupToggled();
            gbApp.Controls.Add(startupBox);
            trayBox = new CheckBox { Text = "Keep running in the system tray when closed", Location = new Point(340, 20), Size = new Size(330, 20) };
            trayBox.CheckedChanged += (s, e) => { if (!loadingUi) { settings.KeepInTray = trayBox.Checked; SaveSettings(); } };
            gbApp.Controls.Add(trayBox);
            autoStreamBox = new CheckBox { Text = "Start streaming when the app opens", Location = new Point(16, 42), Size = new Size(320, 20) };
            autoStreamBox.CheckedChanged += (s, e) => { if (!loadingUi) { settings.AutoStart = autoStreamBox.Checked; SaveSettings(); } };
            gbApp.Controls.Add(autoStreamBox);
            autoListenBox = new CheckBox { Text = "Start listening when the app opens", Location = new Point(340, 42), Size = new Size(330, 20) };
            autoListenBox.CheckedChanged += (s, e) => { if (!loadingUi) { settings.AutoListen = autoListenBox.Checked; SaveSettings(); } };
            gbApp.Controls.Add(autoListenBox);

            // Start / state
            startBtn = new Button { Text = "Start streaming", Location = new Point(12, 520), Size = new Size(180, 44), Font = new Font("Segoe UI", 11F, FontStyle.Bold) };
            startBtn.Click += (s, e) => StartStop();
            Controls.Add(startBtn);
            stateLabel = new Label { Text = "Stopped", Location = new Point(204, 522), Size = new Size(484, 22), Font = new Font("Segoe UI", 11F, FontStyle.Bold), ForeColor = Muted };
            Controls.Add(stateLabel);
            Controls.Add(new Label
            {
                Text = "Don't stream from this PC and the Pi to the same receivers at the same time.",
                Location = new Point(204, 546), Size = new Size(484, 18), ForeColor = Muted
            });

            // Log
            logBox = new TextBox
            {
                Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, WordWrap = true,
                Location = new Point(12, 572), Size = new Size(676, 96),
                Font = new Font("Consolas", 8.5F), BackColor = SystemColors.Window
            };
            Controls.Add(logBox);

            ResumeLayout(false);
            PerformLayout();
        }

        void BuildTray()
        {
            var menu = new ContextMenuStrip();
            var miOpen = new ToolStripMenuItem("Open " + AppName, null, (s, e) => ShowFromTray());
            miOpen.Font = new Font(miOpen.Font, FontStyle.Bold);
            miStream = new ToolStripMenuItem("Start streaming", null, (s, e) => StartStop());
            miListen = new ToolStripMenuItem("Start listening", null, (s, e) => ListenStartStop());
            var miExit = new ToolStripMenuItem("Exit", null, (s, e) => ExitApp());
            menu.Items.AddRange(new ToolStripItem[] { miOpen, new ToolStripSeparator(), miStream, miListen, new ToolStripSeparator(), miExit });
            menu.Opening += (s, e) =>
            {
                miStream.Text = engine.Running ? "Stop streaming" : "Start streaming";
                miListen.Text = listener.Running ? "Stop listening" : "Start listening";
            };
            tray = new NotifyIcon { Icon = Icon ?? SystemIcons.Application, Text = AppName, ContextMenuStrip = menu, Visible = true };
            tray.DoubleClick += (s, e) => ShowFromTray();
        }

        GroupBox Group(string text, int x, int y, int w, int h)
        {
            var g = new GroupBox { Text = text, Location = new Point(x, y), Size = new Size(w, h) };
            Controls.Add(g);
            return g;
        }

        static Label AddLabel(Control parent, string text, int x, int y, int width = 0)
        {
            var l = new Label { Text = text, Location = new Point(x, y) };
            if (width > 0) l.Size = new Size(width, 18); else l.AutoSize = true;
            parent.Controls.Add(l);
            return l;
        }

        // ------------------------------------------------------------------ settings <-> UI

        void ApplySettingsToUi()
        {
            loadingUi = true;
            try
            {
                LoadDevices();
                LoadSpeakers();
                LoadAdapters();
                for (int i = 0; i < 4; i++)
                {
                    outOn[i].Checked = settings.Outputs[i].Enabled;
                    outHost[i].Text = settings.Outputs[i].Host;
                    outPort[i].Value = Math.Max(1, Math.Min(65534, settings.Outputs[i].Port));
                }
                ttlBox.Value = Math.Max(1, Math.Min(255, settings.Ttl));
                int bi = Array.IndexOf(Bitrates, settings.BitrateKbps);
                bitrateBox.SelectedIndex = bi >= 0 ? bi : Array.IndexOf(Bitrates, 96);
                gainBox.Value = Math.Max(-20m, Math.Min(20m, settings.GainDb));
                limiterBox.Checked = settings.Limiter;
                listenAddr.Text = settings.ListenAddress;
                listenPort.Value = Math.Max(1, Math.Min(65535, settings.ListenPort));
                volumeBar.Value = Math.Max(0, Math.Min(100, settings.ListenVolume));
                autoStreamBox.Checked = settings.AutoStart;
                autoListenBox.Checked = settings.AutoListen;
                trayBox.Checked = settings.KeepInTray;
                startupBox.Checked = StartupCommand() != null;
            }
            finally { loadingUi = false; }
        }

        Settings ReadUi()
        {
            var s = Settings.Defaults();
            var mic = micBox.SelectedItem as AudioDevice;
            s.MicId = mic != null ? mic.Id : "";
            s.MicName = mic != null && mic.Id != "" && mic.Id != "tone" ? mic.Name : "";
            for (int i = 0; i < 4; i++)
                s.Outputs[i] = new OutputSettings { Enabled = outOn[i].Checked, Host = outHost[i].Text.Trim(), Port = (int)outPort[i].Value };
            var ad = adapterBox.SelectedItem as AdapterItem;
            s.MulticastAdapter = ad != null ? ad.Ip : "";
            s.Ttl = (int)ttlBox.Value;
            s.BitrateKbps = Bitrates[Math.Max(0, bitrateBox.SelectedIndex)];
            s.GainDb = gainBox.Value;
            s.Limiter = limiterBox.Checked;
            s.ListenAddress = listenAddr.Text.Trim();
            s.ListenPort = (int)listenPort.Value;
            var spk = speakerBox.SelectedItem as AudioDevice;
            s.ListenDeviceId = spk != null ? spk.Id : "";
            s.ListenDeviceName = spk != null && spk.Id != "" && spk.Id != "null" ? spk.Name : "";
            s.ListenVolume = volumeBar.Value;
            s.AutoStart = autoStreamBox.Checked;
            s.AutoListen = autoListenBox.Checked;
            s.KeepInTray = trayBox.Checked;
            return s;
        }

        void SaveSettings()
        {
            try { settings.Save(settingsPath); }
            catch (Exception ex) { AppendLog("Could not save settings: " + ex.Message); }
        }

        void LoadDevices()
        {
            FillDeviceBox(micBox, true, settings.MicId, settings.MicName);
        }

        void LoadSpeakers()
        {
            FillDeviceBox(speakerBox, false, settings.ListenDeviceId, settings.ListenDeviceName);
        }

        void FillDeviceBox(ComboBox box, bool microphones, string savedId, string savedName)
        {
            string kind = microphones ? "microphone" : "speakers";
            box.BeginUpdate();
            box.Items.Clear();
            string defId = null;
            List<AudioDevice> list;
            try { list = microphones ? Wasapi.ListMicrophones(out defId) : Wasapi.ListSpeakers(out defId); }
            catch (Exception ex) { list = new List<AudioDevice>(); AppendLog("Could not list " + kind + ": " + ex.Message); }
            string defName = list.Where(d => d.Id == defId).Select(d => d.Name).FirstOrDefault();
            box.Items.Add(new AudioDevice { Id = "", Name = "Windows default " + kind + (defName != null ? "  (now: " + defName + ")" : "") });
            foreach (var d in list) box.Items.Add(d);
            if (microphones) box.Items.Add(new AudioDevice { Id = "tone", Name = "Test tone (beeps, for testing receivers)" });
            if (!microphones && savedId == "null") box.Items.Add(new AudioDevice { Id = "null", Name = "No sound (statistics only)" });

            savedId = savedId ?? "";
            int sel = -1;
            for (int i = 0; i < box.Items.Count; i++)
                if (((AudioDevice)box.Items[i]).Id == savedId) { sel = i; break; }
            if (sel < 0 && !string.IsNullOrEmpty(savedName))
                for (int i = 1; i < box.Items.Count; i++)
                {
                    var d = (AudioDevice)box.Items[i];
                    if (d.Name == savedName && d.Id != "tone" && d.Id != "null") { sel = i; break; }
                }
            if (sel < 0 && savedId.Length > 0)
            {
                // Keep the saved device (wait for it) instead of silently using another one.
                string name = string.IsNullOrEmpty(savedName) ? "Saved " + kind : savedName;
                box.Items.Insert(1, new AudioDevice { Id = savedId, Name = name, Missing = true });
                sel = 1;
                AppendLog("The saved " + kind + " \"" + name + "\" is not connected. Plug it in (it is used as soon as it appears), or choose another.");
            }
            box.SelectedIndex = sel < 0 ? 0 : sel;
            box.EndUpdate();
        }

        void LoadAdapters()
        {
            adapterBox.Items.Clear();
            adapterBox.Items.Add(new AdapterItem { Ip = "", Text = "Automatic (Windows chooses)" });
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                        string ip = ua.Address.ToString();
                        if (ip.StartsWith("169.254.")) continue;
                        adapterBox.Items.Add(new AdapterItem { Ip = ip, Text = ip + "   " + ni.Name });
                    }
                }
            }
            catch (Exception ex) { AppendLog("Could not list network adapters: " + ex.Message); }
            int sel = 0;
            for (int i = 1; i < adapterBox.Items.Count; i++)
                if (((AdapterItem)adapterBox.Items[i]).Ip == settings.MulticastAdapter) { sel = i; break; }
            if (sel == 0 && !string.IsNullOrEmpty(settings.MulticastAdapter))
                AppendLog("The saved multicast network " + settings.MulticastAdapter + " is not on this PC (yet). Using automatic.");
            adapterBox.SelectedIndex = sel;
        }

        IPAddress SelectedAdapter()
        {
            var ad = adapterBox.SelectedItem as AdapterItem;
            IPAddress ip;
            return ad != null && ad.Ip.Length > 0 && IPAddress.TryParse(ad.Ip, out ip) ? ip : null;
        }

        // ------------------------------------------------------------------ start / stop streaming

        void StartStop()
        {
            if (engine.Running)
            {
                engine.Stop();
                SetEditing(true);
                startBtn.Text = "Start streaming";
                RefreshStatus();
                return;
            }
            settings = ReadUi();
            if (!settings.Outputs.Any(o => o.Enabled && o.Host.Length > 0))
            {
                ReportError("Turn on at least one output and enter its address.");
                return;
            }
            SaveSettings();
            try { engine.Start(settings, SelectedAdapter()); }
            catch (Exception ex)
            {
                AppendLog("Could not start streaming: " + ex.Message);
                ReportError("Could not start streaming:\r\n\r\n" + ex.Message);
                return;
            }
            shownDb = -100f;
            SetEditing(false);
            startBtn.Text = "Stop streaming";
        }

        void SetEditing(bool on)
        {
            foreach (Control c in new Control[] { micBox, refreshBtn, adapterBox, ttlBox, bitrateBox, gainBox, limiterBox })
                c.Enabled = on;
            for (int i = 0; i < 4; i++) { outOn[i].Enabled = on; outHost[i].Enabled = on; outPort[i].Enabled = on; }
        }

        // ------------------------------------------------------------------ start / stop listening

        void ListenStartStop()
        {
            if (listenRetryTimer != null) { listenRetryTimer.Stop(); listenRetryTimer = null; }
            if (listener.Running)
            {
                listener.Stop();
                SetListenEditing(true);
                listenBtn.Text = "Start listening";
                RefreshStatus();
                return;
            }
            StartListening(false);
        }

        void StartListening(bool automatic)
        {
            settings = ReadUi();
            SaveSettings();
            try
            {
                listener.Start(settings.ListenAddress, settings.ListenPort, SelectedAdapter(), settings.ListenDeviceId, settings.ListenVolume / 100f);
            }
            catch (Exception ex)
            {
                AppendLog("Could not start listening: " + ex.Message + (automatic ? " Trying again in 5 seconds." : ""));
                if (automatic)
                {
                    // e.g. right after Windows starts, before the network is ready
                    listenRetryTimer = new Timer { Interval = 5000 };
                    listenRetryTimer.Tick += (s, a) => { listenRetryTimer.Stop(); listenRetryTimer = null; if (!listener.Running) StartListening(true); };
                    listenRetryTimer.Start();
                }
                else ReportError("Could not start listening:\r\n\r\n" + ex.Message);
                return;
            }
            listenDb = -100f;
            SetListenEditing(false);
            listenBtn.Text = "Stop listening";
        }

        void SetListenEditing(bool on)
        {
            listenAddr.Enabled = on;
            listenPort.Enabled = on;
            speakerBox.Enabled = on;
        }

        // ------------------------------------------------------------------ status

        void RefreshStatus()
        {
            if (engine.Running)
            {
                float inPk, outPk;
                engine.TakeUiPeaks(out inPk, out outPk);
                float db = inPk > 0 ? (float)(20 * Math.Log10(inPk)) : -100f;
                shownDb = Math.Max(db, shownDb - 2f);
                meter.LevelDb = shownDb;
                SetText(levelLabel, shownDb > -90 ? shownDb.ToString("0") + " dB" : "silent", Color.Black);
                var t = DateTime.UtcNow - engine.StartedUtc;
                string ms = engine.MicStatus;
                string clock = ((int)t.TotalHours).ToString("00") + ":" + t.Minutes.ToString("00") + ":" + t.Seconds.ToString("00");
                if (ms.StartsWith("Problem")) SetText(stateLabel, "Waiting for microphone   " + clock, Warn);
                else SetText(stateLabel, "Streaming   " + clock, Good);
                SetText(micStatusLabel, ms.Length == 0 ? "Starting..." : ms, ms.StartsWith("Problem") ? Bad : Muted);
                var dests = engine.Destinations;
                for (int i = 0; i < 4; i++)
                {
                    var d = dests.FirstOrDefault(x => x.Name == Settings.OutputNames[i]);
                    if (d == null) { SetText(outStatus[i], "Off", Muted); continue; }
                    bool ok;
                    string st = d.Status(out ok);
                    SetText(outStatus[i], st, ok ? Good : (st.StartsWith("Looking") || st.StartsWith("Waiting") ? Warn : Bad));
                }
            }
            else
            {
                meter.LevelDb = -100f;
                SetText(levelLabel, "", Color.Black);
                SetText(stateLabel, "Stopped", Muted);
                SetText(micStatusLabel, "Not streaming", Muted);
                for (int i = 0; i < 4; i++)
                    SetText(outStatus[i], outOn[i].Checked && outHost[i].Text.Trim().Length > 0 ? "Ready" : "Off", Muted);
            }

            if (listener.Running)
            {
                float pk = listener.TakePeak();
                float db = pk > 0 ? (float)(20 * Math.Log10(pk)) : -100f;
                listenDb = Math.Max(db, listenDb - 2f);
                listenMeter.LevelDb = listenDb;
                int sev;
                string st = listener.Status(out sev);
                SetText(listenStatus, st, sev == 0 ? Good : sev == 1 ? Warn : Bad);
            }
            else
            {
                listenMeter.LevelDb = -100f;
                SetText(listenStatus, listenRetryTimer != null ? "Retrying..." : "Not listening", Muted);
            }

            string tip = AppName + ": " + (engine.Running ? "streaming" : "not streaming") + (listener.Running ? ", listening" : "");
            if (tip.Length > 63) tip = tip.Substring(0, 63);
            if (tray.Text != tip) tray.Text = tip;
        }

        void SetText(Label l, string text, Color color)
        {
            if (l.Text != text)
            {
                l.Text = text;
                tips.SetToolTip(l, text);   // full text on hover when it is cut off
            }
            if (l.ForeColor != color) l.ForeColor = color;
        }

        void ReportError(string message)
        {
            if (Visible) MessageBox.Show(this, message, AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            else tray.ShowBalloonTip(5000, AppName, message.Replace("\r\n\r\n", " "), ToolTipIcon.Warning);
        }

        // ------------------------------------------------------------------ Start with Windows

        string StartupValue { get { return "\"" + Application.ExecutablePath + "\" --background"; } }

        string StartupCommand()
        {
            try
            {
                using (var k = Registry.CurrentUser.OpenSubKey(runKeyPath))
                    return k == null ? null : k.GetValue(AppName) as string;
            }
            catch { return null; }
        }

        void SetStartup(bool on)
        {
            using (var k = Registry.CurrentUser.CreateSubKey(runKeyPath))
            {
                if (on) k.SetValue(AppName, StartupValue);
                else k.DeleteValue(AppName, false);
            }
        }

        void OnStartupToggled()
        {
            if (loadingUi) return;
            try
            {
                SetStartup(startupBox.Checked);
                if (startupBox.Checked)
                {
                    AppendLog("Start with Windows: on. " + AppName + " will start in the system tray when you sign in to Windows.");
                    if (!autoStreamBox.Checked && !autoListenBox.Checked)
                    {
                        autoStreamBox.Checked = true;
                        AppendLog("Also turned on \"Start streaming when the app opens\" (untick it if you only want the app to start).");
                    }
                }
                else AppendLog("Start with Windows: off.");
            }
            catch (Exception ex)
            {
                AppendLog("Could not change Start with Windows: " + ex.Message);
                loadingUi = true;
                startupBox.Checked = StartupCommand() != null;
                loadingUi = false;
            }
        }

        // ------------------------------------------------------------------ log

        void OnEngineLog(string msg)
        {
            string line = DateTime.Now.ToString("HH:mm:ss") + "  " + msg;
            WriteLogFile(line);
            if (msg.StartsWith("stats:") || msg.StartsWith("listen stats:")) return;   // stats go to the log file only
            try
            {
                if (IsHandleCreated && !IsDisposed) BeginInvoke((Action)(() => AddLogLine(line)));
            }
            catch (InvalidOperationException) { }
        }

        void AppendLog(string msg)
        {
            string line = DateTime.Now.ToString("HH:mm:ss") + "  " + msg;
            WriteLogFile(line);
            AddLogLine(line);
        }

        void AddLogLine(string line)
        {
            if (logBox.IsDisposed) return;
            if (++logLines > 600)
            {
                var keep = logBox.Lines.Skip(logBox.Lines.Length - 400).ToArray();
                logBox.Lines = keep;
                logLines = keep.Length;
            }
            logBox.AppendText(line + Environment.NewLine);
        }

        void WriteLogFile(string line)
        {
            if (string.IsNullOrEmpty(opts.LogPath)) return;
            lock (logFileLock)
            {
                try { File.AppendAllText(opts.LogPath, line + Environment.NewLine); } catch { }
            }
        }

        // ------------------------------------------------------------------ window, tray and startup

        protected override void SetVisibleCore(bool value)
        {
            if (startHidden)
            {
                // "--background": stay in the tray; run the startup actions without showing the window
                startHidden = false;
                if (!IsHandleCreated) CreateHandle();
                base.SetVisibleCore(false);
                BeginInvoke((Action)StartupActions);
                return;
            }
            base.SetVisibleCore(value);
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            if (!startupDone) StartupActions();
        }

        void StartupActions()
        {
            if (startupDone) return;
            startupDone = true;
            AppendLog(AppName + " started" + (opts.Background ? " in the background" : "") + ". Settings: " + settingsPath);

            // keep "Start with Windows" pointing at this exe if it was moved
            string cmd = StartupCommand();
            if (cmd != null && cmd != StartupValue)
            {
                try { SetStartup(true); AppendLog("Updated \"Start with Windows\" to this exe's location."); } catch { }
            }
            if (opts.SetStartup != null) startupBox.Checked = opts.SetStartup.Equals("on", StringComparison.OrdinalIgnoreCase);

            if (opts.AutoStart || settings.AutoStart) StartStop();
            if (opts.AutoListen || settings.AutoListen) StartListening(true);
            if (opts.ExitAfterSeconds > 0)
            {
                var t = new Timer { Interval = opts.ExitAfterSeconds * 1000 };
                t.Tick += (s, a) => { t.Stop(); closeWithoutAsking = true; exiting = true; Close(); };
                t.Start();
            }
            if (!string.IsNullOrEmpty(opts.ScreenshotPath))
            {
                var t = new Timer { Interval = 4000 };
                t.Tick += (s, a) => { t.Stop(); SaveScreenshot(opts.ScreenshotPath); };
                t.Start();
            }
        }

        void ShowFromTray()
        {
            Show();
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            ShowInTaskbar = true;
            Activate();
            BringToFront();
        }

        void HideToTray()
        {
            Hide();
            if (!trayTipShown)
            {
                trayTipShown = true;
                tray.ShowBalloonTip(4000, AppName,
                    "Still running in the background. Double-click the tray icon to open it; right-click for options or Exit.",
                    ToolTipIcon.Info);
            }
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            if (WindowState == FormWindowState.Minimized && trayBox != null && trayBox.Checked && Visible) HideToTray();
        }

        void ExitApp()
        {
            exiting = true;
            Close();
        }

        void SaveScreenshot(string path)
        {
            try
            {
                RefreshStatus();
                using (var bmp = new Bitmap(Width, Height))
                {
                    DrawToBitmap(bmp, new Rectangle(0, 0, Width, Height));
                    bmp.Save(path, ImageFormat.Png);
                }
            }
            catch (Exception ex) { AppendLog("Screenshot failed: " + ex.Message); }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            bool user = e.CloseReason == CloseReason.UserClosing;
            if (user && !exiting && !closeWithoutAsking && trayBox.Checked)
            {
                e.Cancel = true;            // the X button only hides the window
                HideToTray();
                return;
            }
            if (user && !closeWithoutAsking && engine.Running)
            {
                string q = "Streaming is on. Stop streaming and exit " + AppName + "?";
                var answer = Visible
                    ? MessageBox.Show(this, q, AppName, MessageBoxButtons.YesNo, MessageBoxIcon.Question)
                    : MessageBox.Show(q, AppName, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (answer != DialogResult.Yes)
                {
                    e.Cancel = true;
                    exiting = false;
                    return;
                }
            }
            uiTimer.Stop();
            if (listenRetryTimer != null) listenRetryTimer.Stop();
            if (engine.Running) engine.Stop();
            if (listener.Running) listener.Stop();
            try { settings = ReadUi(); SaveSettings(); } catch { }
            if (showWait != null) showWait.Unregister(null);
            tray.Visible = false;
            tray.Dispose();
            base.OnFormClosing(e);
        }
    }

    /// <summary>Simple horizontal level meter, -60 dB to 0 dB.</summary>
    sealed class LevelMeter : Control
    {
        float db = -100f;

        public LevelMeter()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        }

        public float LevelDb
        {
            get { return db; }
            set { if (Math.Abs(value - db) < 0.05f) return; db = value; Invalidate(); }
        }

        static float Pos(float d) { return Math.Max(0f, Math.Min(1f, (d + 60f) / 60f)); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            var r = ClientRectangle;
            using (var bg = new SolidBrush(Color.FromArgb(230, 230, 230))) g.FillRectangle(bg, r);
            int w = (int)(r.Width * Pos(db));
            int x12 = (int)(r.Width * Pos(-12f)), x3 = (int)(r.Width * Pos(-3f));
            Fill(g, Color.FromArgb(46, 160, 67), 0, Math.Min(w, x12), r.Height);
            if (w > x12) Fill(g, Color.FromArgb(212, 167, 44), x12, Math.Min(w, x3) - x12, r.Height);
            if (w > x3) Fill(g, Color.FromArgb(207, 34, 46), x3, w - x3, r.Height);
            using (var pen = new Pen(Color.FromArgb(70, 0, 0, 0)))
                for (int d = -50; d < 0; d += 10)
                {
                    int x = (int)(r.Width * Pos(d));
                    g.DrawLine(pen, x, r.Height - 4, x, r.Height);
                }
            ControlPaint.DrawBorder(g, r, Color.FromArgb(170, 170, 170), ButtonBorderStyle.Solid);
        }

        static void Fill(Graphics g, Color c, int x, int w, int h)
        {
            if (w <= 0) return;
            using (var b = new SolidBrush(c)) g.FillRectangle(b, x, 0, w, h);
        }
    }
}
