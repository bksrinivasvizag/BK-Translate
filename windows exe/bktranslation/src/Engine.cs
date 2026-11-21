using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Concentus.Enums;
using Concentus.Structs;

namespace XlationEncoder
{
    sealed class Target
    {
        public readonly IPAddress Ip;
        public readonly IPEndPoint Rtp, Rtcp;
        public Target(IPAddress ip, int port)
        {
            Ip = ip;
            Rtp = new IPEndPoint(ip, port);
            Rtcp = new IPEndPoint(ip, port + 1);
        }
    }

    /// <summary>
    /// One output. Has its own socket and its own address lookup (repeated every 60 s),
    /// so a failing server never stops the other outputs. Same idea as encode.sh on the Pi.
    /// </summary>
    sealed class Destination
    {
        const int SIO_UDP_CONNRESET = -1744830452;
        public readonly string Name, Host;
        public readonly int Port;
        readonly Action<string> log;
        readonly WaitHandle stop;
        readonly Socket sock;
        volatile Target target;
        volatile string resolveError, sendError;
        long packets, lastSendLogTicks;

        public Destination(string name, string host, int port, IPAddress multicastInterface, int ttl,
                           Action<string> log, WaitHandle stop)
        {
            Name = name; Host = host; Port = port; this.log = log; this.stop = stop;
            sock = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            sock.Blocking = false;
            sock.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, ttl);
            if (multicastInterface != null)
            {
                try { sock.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, multicastInterface.GetAddressBytes()); }
                catch (SocketException ex) { log(name + ": cannot use network adapter " + multicastInterface + " (" + ex.Message + "), using automatic"); }
            }
            try { sock.IOControl(SIO_UDP_CONNRESET, new byte[4], null); } catch { }
            var t = new Thread(ResolveLoop) { IsBackground = true, Name = "resolve " + name };
            t.Start();
        }

        public long Packets { get { return Interlocked.Read(ref packets); } }

        void ResolveLoop()
        {
            string lastLogged = null;
            DateTime lastLogTime = DateTime.MinValue;
            IPAddress literal;
            bool isLiteral = IPAddress.TryParse(Host, out literal);
            while (true)
            {
                int waitMs;
                try
                {
                    IPAddress ip = literal;
                    if (!isLiteral)
                    {
                        ip = null;
                        foreach (var a in Dns.GetHostAddresses(Host))
                            if (a.AddressFamily == AddressFamily.InterNetwork) { ip = a; break; }
                        if (ip == null) throw new Exception("it has no IPv4 address");
                    }
                    else if (ip.AddressFamily != AddressFamily.InterNetwork) throw new Exception("only IPv4 addresses are supported");
                    var cur = target;
                    if (cur == null || !cur.Ip.Equals(ip))
                    {
                        target = new Target(ip, Port);
                        log(isLiteral ? Name + ": sending to " + ip + ":" + Port
                                      : Name + ": " + Host + " -> " + ip + ":" + Port);
                    }
                    resolveError = null;
                    lastLogged = null;
                    waitMs = isLiteral ? Timeout.Infinite : 60000;
                }
                catch (Exception ex)
                {
                    string msg = ex.Message;
                    resolveError = msg;
                    if (msg != lastLogged || DateTime.UtcNow - lastLogTime > TimeSpan.FromMinutes(1))
                    {
                        var cur = target;
                        log(Name + ": cannot find " + Host + " (" + msg + "). Retrying every 5 s" +
                            (cur != null ? "; still sending to " + cur.Ip : "") + ".");
                        lastLogged = msg;
                        lastLogTime = DateTime.UtcNow;
                    }
                    waitMs = 5000;
                }
                if (stop.WaitOne(waitMs)) return;
            }
        }

        public void Send(byte[] data, int length, bool rtcp)
        {
            var t = target;
            if (t == null) return;
            try
            {
                sock.SendTo(data, 0, length, SocketFlags.None, rtcp ? t.Rtcp : t.Rtp);
                if (!rtcp) { Interlocked.Increment(ref packets); sendError = null; }
            }
            catch (SocketException ex)
            {
                sendError = ex.Message;
                long now = DateTime.UtcNow.Ticks;
                if (now - Interlocked.Read(ref lastSendLogTicks) > TimeSpan.TicksPerSecond * 5)
                {
                    Interlocked.Exchange(ref lastSendLogTicks, now);
                    log(Name + " (" + Host + "): " + ex.Message);
                }
            }
            catch (ObjectDisposedException) { }
        }

        public string Status(out bool ok)
        {
            ok = false;
            var t = target;
            if (t == null) return resolveError != null ? "Can't find address: " + resolveError : "Looking up address...";
            string se = sendError;
            if (se != null) return "Send error: " + se;
            long n = Packets;
            if (n == 0) return "Waiting for audio (" + t.Ip + ")";
            ok = true;
            return "OK: " + t.Ip + ", " + n.ToString("N0") + " sent";
        }

        public void Close()
        {
            try { sock.Close(); } catch { }
        }
    }

    /// <summary>
    /// Microphone -> gain/limiter -> Opus (48 kHz, mono, 20 ms frames) -> RTP payload type 96
    /// -> every output. RTCP sender reports go to port + 1 every 5 seconds.
    /// </summary>
    sealed class StreamEngine
    {
        public event Action<string> Log;
        public bool VerboseStats;
        public volatile bool Running;
        public volatile string MicStatus = "";
        public DateTime StartedUtc;

        const int FrameSamples = 960;     // 20 ms at 48 kHz
        const int PayloadType = 96;

        readonly object statsLock = new object();
        Settings settings;
        Destination[] dests = new Destination[0];
        ManualResetEvent stop;
        Thread audioThread, rtcpThread;
        OpusEncoder encoder;
        AudioProcessor proc;
        readonly short[] frame = new short[FrameSamples];
        int framePos;
        readonly byte[] opus = new byte[4000];
        readonly byte[] packet = new byte[4012];
        ushort seq;
        uint timestamp, ssrc;
        bool marker;
        long packetCount, octetCount;
        readonly Stopwatch sinceLastPacket = new Stopwatch();
        float uiIn, uiOut, statIn, statOut;
        double encodeMs;
        int encodeCount;

        public Destination[] Destinations { get { return dests; } }

        public void Start(Settings s, IPAddress multicastInterface)
        {
            if (Running) return;
            settings = s;
            stop = new ManualResetEvent(false);
            var rnd = new Random();
            ssrc = (uint)rnd.Next() ^ ((uint)rnd.Next() << 1);
            seq = (ushort)rnd.Next(65536);
            timestamp = (uint)rnd.Next();
            marker = true;
            packetCount = octetCount = 0;
            sinceLastPacket.Reset();

            encoder = OpusEncoder.Create(48000, 1, OpusApplication.OPUS_APPLICATION_AUDIO);
            encoder.Bitrate = s.BitrateKbps * 1000;
            encoder.Complexity = 10;
            encoder.UseVBR = true;
            encoder.UseConstrainedVBR = false;
            encoder.SignalType = OpusSignal.OPUS_SIGNAL_AUTO;
            proc = new AudioProcessor((double)s.GainDb, s.Limiter);

            Write("Starting: Opus " + s.BitrateKbps + " kbit/s, 48000 Hz mono, RTP payload " + PayloadType +
                  ", gain " + s.GainDb.ToString("+0.#;-0.#;0") + " dB, limiter " + (s.Limiter ? "on" : "off"));
            var list = new List<Destination>();
            try
            {
                for (int i = 0; i < 4; i++)
                {
                    var o = s.Outputs[i];
                    if (!o.Enabled || string.IsNullOrWhiteSpace(o.Host)) { Write(Settings.OutputNames[i] + ": off"); continue; }
                    list.Add(new Destination(Settings.OutputNames[i], o.Host.Trim(), o.Port, multicastInterface, s.Ttl, Write, stop));
                }
            }
            catch
            {
                stop.Set();
                foreach (var d in list) d.Close();
                throw;
            }
            dests = list.ToArray();
            StartedUtc = DateTime.UtcNow;
            Running = true;

            audioThread = new Thread(AudioLoop) { IsBackground = true, Name = "audio" };
            audioThread.SetApartmentState(ApartmentState.MTA);
            audioThread.Start();
            rtcpThread = new Thread(RtcpLoop) { IsBackground = true, Name = "rtcp" };
            rtcpThread.Start();
        }

        public void Stop()
        {
            if (!Running) return;
            stop.Set();
            if (audioThread != null) audioThread.Join(3000);
            if (rtcpThread != null) rtcpThread.Join(1000);
            foreach (var d in dests) d.Close();
            Running = false;
            MicStatus = "";
            Write("Stopped. Sent " + Interlocked.Read(ref packetCount).ToString("N0") + " packets to each output.");
        }

        public void TakeUiPeaks(out float input, out float output)
        {
            lock (statsLock) { input = uiIn; output = uiOut; uiIn = uiOut = 0; }
        }

        void Write(string msg)
        {
            var h = Log;
            if (h != null) h(msg);
        }

        void AudioLoop()
        {
            string lastErr = null;
            DateTime lastErrTime = DateTime.MinValue;
            while (!stop.WaitOne(0))
            {
                framePos = 0;
                try
                {
                    if (settings.MicId == "tone")
                    {
                        MicStatus = "Test tone (1 kHz beeps)";
                        Write("Input: test tone (1 kHz beeps)");
                        ToneSource.Run(OnSamples, stop);
                    }
                    else
                    {
                        Wasapi.Capture(settings.MicId, OnSamples, stop, name =>
                        {
                            MicStatus = name;
                            Write("Microphone: " + name);
                            lastErr = null;
                        });
                    }
                }
                catch (Exception ex)
                {
                    string msg = ex is AudioException ? ex.Message : ex.GetType().Name + ": " + ex.Message;
                    MicStatus = "Problem: " + msg;
                    if (msg != lastErr || DateTime.UtcNow - lastErrTime > TimeSpan.FromMinutes(1))
                    {
                        Write("Microphone problem: " + msg + ". Trying again every 3 seconds.");
                        lastErr = msg;
                        lastErrTime = DateTime.UtcNow;
                    }
                }
                if (stop.WaitOne(3000)) break;
            }
        }

        void OnSamples(float[] buf, int n)
        {
            float inPk = 0, outPk = 0;
            for (int i = 0; i < n; i++)
            {
                float x = buf[i];
                float ax = x < 0 ? -x : x;
                if (ax > inPk) inPk = ax;
                float y = proc.Process(x);
                float ay = y < 0 ? -y : y;
                if (ay > outPk) outPk = ay;
                int v = (int)Math.Round(y * 32767f);
                if (v > 32767) v = 32767; else if (v < -32768) v = -32768;
                frame[framePos++] = (short)v;
                if (framePos == FrameSamples) { framePos = 0; EncodeAndSend(); }
            }
            lock (statsLock)
            {
                if (inPk > uiIn) uiIn = inPk;
                if (outPk > uiOut) uiOut = outPk;
                if (inPk > statIn) statIn = inPk;
                if (outPk > statOut) statOut = outPk;
            }
        }

        void EncodeAndSend()
        {
            long t0 = Stopwatch.GetTimestamp();
            int len;
            try { len = encoder.Encode(frame, 0, FrameSamples, opus, 0, opus.Length); }
            catch (Exception ex) { Write("Opus encoder error: " + ex.Message); return; }
            double ms = (Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency;
            if (len <= 0) return;

            uint ts; ushort sq; bool m;
            lock (statsLock)
            {
                // After a pause (microphone restarted), move the timestamp on by the gap.
                if (sinceLastPacket.IsRunning && sinceLastPacket.ElapsedMilliseconds > 200)
                {
                    long gapFrames = sinceLastPacket.ElapsedMilliseconds / 20;
                    timestamp += (uint)((gapFrames - 1) * FrameSamples);
                    marker = true;
                }
                ts = timestamp; sq = seq; m = marker;
                seq++;
                timestamp += FrameSamples;
                marker = false;
                packetCount++;
                octetCount += len;
                encodeMs += ms;
                encodeCount++;
                sinceLastPacket.Restart();
            }

            packet[0] = 0x80;                                   // RTP version 2
            packet[1] = (byte)((m ? 0x80 : 0) | PayloadType);
            packet[2] = (byte)(sq >> 8); packet[3] = (byte)sq;
            packet[4] = (byte)(ts >> 24); packet[5] = (byte)(ts >> 16); packet[6] = (byte)(ts >> 8); packet[7] = (byte)ts;
            packet[8] = (byte)(ssrc >> 24); packet[9] = (byte)(ssrc >> 16); packet[10] = (byte)(ssrc >> 8); packet[11] = (byte)ssrc;
            Buffer.BlockCopy(opus, 0, packet, 12, len);
            foreach (var d in dests) d.Send(packet, 12 + len, false);
        }

        void RtcpLoop()
        {
            var buf = new byte[128];
            while (!stop.WaitOne(5000))
            {
                uint ts, pc, oc;
                lock (statsLock) { ts = timestamp; pc = (uint)packetCount; oc = (uint)octetCount; }
                if (pc > 0)
                {
                    int len = BuildSenderReport(buf, ts, pc, oc);
                    foreach (var d in dests) d.Send(buf, len, true);
                }
                if (VerboseStats) WriteStats();
            }
        }

        int BuildSenderReport(byte[] b, uint rtpTs, uint packets, uint octets)
        {
            long ticks = (DateTime.UtcNow - new DateTime(1900, 1, 1, 0, 0, 0, DateTimeKind.Utc)).Ticks;
            uint sec = (uint)(ticks / TimeSpan.TicksPerSecond);
            uint frac = (uint)((ticks % TimeSpan.TicksPerSecond) * 4294967296.0 / TimeSpan.TicksPerSecond);
            int p = 0;
            b[p++] = 0x80; b[p++] = 200; Put16(b, ref p, 6);     // Sender Report, 7 words
            Put32(b, ref p, ssrc); Put32(b, ref p, sec); Put32(b, ref p, frac);
            Put32(b, ref p, rtpTs); Put32(b, ref p, packets); Put32(b, ref p, octets);
            byte[] cname = Encoding.ASCII.GetBytes("bktranslation");
            int start = p;
            b[p++] = 0x81; b[p++] = 202; p += 2;                 // SDES with one CNAME item
            Put32(b, ref p, ssrc);
            b[p++] = 1; b[p++] = (byte)cname.Length;
            Buffer.BlockCopy(cname, 0, b, p, cname.Length); p += cname.Length;
            b[p++] = 0;
            while ((p - start) % 4 != 0) b[p++] = 0;
            int words = (p - start) / 4 - 1;
            b[start + 2] = (byte)(words >> 8); b[start + 3] = (byte)words;
            return p;
        }

        void WriteStats()
        {
            float i, o; double enc;
            lock (statsLock)
            {
                i = statIn; o = statOut; statIn = statOut = 0;
                enc = encodeCount > 0 ? encodeMs / encodeCount : 0;
                encodeMs = 0; encodeCount = 0;
            }
            Write("stats: mic peak " + Db(i).ToString("0.0") + " dB, sent peak " + Db(o).ToString("0.0") +
                  " dB, encode " + enc.ToString("0.00") + " ms/frame, " +
                  string.Join(", ", dests.Select(d => d.Name + " " + d.Packets)));
        }

        static double Db(float x) { return x > 0 ? 20 * Math.Log10(x) : -120; }
        static void Put16(byte[] b, ref int p, int v) { b[p++] = (byte)(v >> 8); b[p++] = (byte)v; }
        static void Put32(byte[] b, ref int p, uint v) { b[p++] = (byte)(v >> 24); b[p++] = (byte)(v >> 16); b[p++] = (byte)(v >> 8); b[p++] = (byte)v; }
    }
}
