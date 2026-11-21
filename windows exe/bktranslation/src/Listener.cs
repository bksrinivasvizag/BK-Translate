using System;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Threading;
using Concentus.Structs;

namespace XlationEncoder
{
    /// <summary>
    /// Receives an RTP/Opus stream (multicast or sent to this PC), decodes it and plays it.
    /// Keeps about 100 ms of audio buffered (like the old Pi receiver's rtpjitterbuffer latency=100),
    /// fills lost packets with Opus concealment, and slowly corrects clock drift.
    /// </summary>
    sealed class StreamListener
    {
        public event Action<string> Log;
        public bool VerboseStats;
        public volatile bool Running;
        public volatile string DeviceStatus = "";

        const int TargetSamples = 4800;        // 100 ms at 48 kHz
        const int Tolerance = 1440;            // +-30 ms before drift correction
        const int MaxSamples = 48000;          // never queue more than 1 s
        const int RingSize = MaxSamples + 6000;

        readonly object sync = new object();
        readonly float[] ring = new float[RingSize];
        int ringRead, ringCount, driftCounter;
        bool playing;
        float volume = 1f, peakUi, peakStat;

        ManualResetEvent stop;
        Thread recvThread, playThread;
        Socket sock;
        OpusDecoder decoder;
        readonly short[] pcm = new short[5760];
        string label, deviceId;
        long startTicks;

        // receive state (receive thread only)
        bool haveSsrc, haveSeq;
        uint ssrc;
        ushort expectedSeq;
        long lastLockedTicks, lastBadLogTicks;

        // stats (read by the UI)
        long packets, lost, late, underruns, lastPacketTicks, otherSenderTicks;
        volatile string senderIp = "", otherSenderIp = "";

        public float Volume { set { lock (sync) volume = value; } }

        public void Start(string address, int port, IPAddress localIf, string speakerId, float vol)
        {
            if (Running) return;
            IPAddress group = null;
            if (!string.IsNullOrWhiteSpace(address) && !IPAddress.TryParse(address.Trim(), out group))
                throw new ArgumentException("The listen address must be an IP address such as 239.100.0.1, or empty to receive audio sent to this PC.");
            if (group != null && group.AddressFamily != AddressFamily.InterNetwork)
                throw new ArgumentException("Only IPv4 addresses are supported.");
            bool multicast = group != null && (group.GetAddressBytes()[0] & 0xF0) == 224;

            var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            try
            {
                s.ExclusiveAddressUse = false;
                s.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                s.ReceiveBufferSize = 1 << 20;
                s.Bind(new IPEndPoint(IPAddress.Any, port));
                if (multicast)
                    s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership,
                        localIf != null ? new MulticastOption(group, localIf) : new MulticastOption(group));
                s.ReceiveTimeout = 500;
            }
            catch
            {
                s.Close();
                throw;
            }
            sock = s;
            decoder = OpusDecoder.Create(48000, 1);
            deviceId = speakerId;
            label = (multicast ? group.ToString() : "this PC") + ":" + port;
            lock (sync) { ringRead = ringCount = 0; playing = false; volume = vol; peakUi = peakStat = 0; }
            haveSsrc = haveSeq = false;
            packets = lost = late = underruns = lastPacketTicks = otherSenderTicks = 0;
            senderIp = otherSenderIp = "";
            startTicks = DateTime.UtcNow.Ticks;
            stop = new ManualResetEvent(false);
            Running = true;
            Write("Listening on " + label + (multicast && localIf != null ? " (network " + localIf + ")" : ""));
            recvThread = new Thread(ReceiveLoop) { IsBackground = true, Name = "listen-receive" };
            recvThread.Start();
            playThread = new Thread(PlayLoop) { IsBackground = true, Name = "listen-play" };
            playThread.SetApartmentState(ApartmentState.MTA);
            playThread.Start();
        }

        public void Stop()
        {
            if (!Running) return;
            stop.Set();
            try { sock.Close(); } catch { }
            if (recvThread != null) recvThread.Join(2000);
            if (playThread != null) playThread.Join(3000);
            Running = false;
            DeviceStatus = "";
            Write("Stopped listening. Received " + Interlocked.Read(ref packets).ToString("N0") + " packets, " +
                  Interlocked.Read(ref lost).ToString("N0") + " lost.");
        }

        public float TakePeak()
        {
            lock (sync) { float p = peakUi; peakUi = 0; return p; }
        }

        /// <summary>severity: 0 = fine, 1 = waiting, 2 = problem.</summary>
        public string Status(out int severity)
        {
            severity = 0;
            if (!Running) return "";
            string dev = DeviceStatus;
            if (dev.StartsWith("Problem")) { severity = 2; return "Speakers: " + dev; }
            long now = DateTime.UtcNow.Ticks;
            long lp = Interlocked.Read(ref lastPacketTicks);
            if (lp == 0)
            {
                severity = 1;
                return (now - startTicks) < 5 * TimeSpan.TicksPerSecond
                    ? "Waiting for audio on " + label + "..."
                    : "No audio on " + label + " yet. Check the sender, the Multicast network adapter and Windows Firewall.";
            }
            double ago = (now - lp) / (double)TimeSpan.TicksPerSecond;
            if (ago > 2) { severity = 1; return "No audio for " + (int)ago + " s (last from " + senderIp + ")"; }
            if (now - Interlocked.Read(ref otherSenderTicks) < 3 * TimeSpan.TicksPerSecond)
            {
                severity = 2;
                return "Two senders on this address: " + senderIp + " and " + otherSenderIp + ". Stop one of them!";
            }
            return "Playing from " + senderIp + ": " + Interlocked.Read(ref packets).ToString("N0") + " packets, " +
                   Interlocked.Read(ref lost).ToString("N0") + " lost";
        }

        void Write(string msg)
        {
            var h = Log;
            if (h != null) h(msg);
        }

        // ------------------------------------------------------------------ receive + decode

        void ReceiveLoop()
        {
            var buf = new byte[4096];
            long nextStats = DateTime.UtcNow.Ticks + 5 * TimeSpan.TicksPerSecond;
            while (!stop.WaitOne(0))
            {
                if (VerboseStats && DateTime.UtcNow.Ticks >= nextStats)
                {
                    nextStats += 5 * TimeSpan.TicksPerSecond;
                    WriteStats();
                }
                int n;
                EndPoint from = new IPEndPoint(IPAddress.Any, 0);
                try { n = sock.ReceiveFrom(buf, ref from); }
                catch (SocketException ex)
                {
                    if (ex.SocketErrorCode == SocketError.TimedOut || ex.SocketErrorCode == SocketError.ConnectionReset) continue;
                    if (stop.WaitOne(0)) break;
                    Write("Listen: " + ex.Message);
                    stop.WaitOne(1000);
                    continue;
                }
                catch (ObjectDisposedException) { break; }
                try { HandlePacket(buf, n, ((IPEndPoint)from).Address.ToString()); }
                catch (Exception ex)
                {
                    long now = DateTime.UtcNow.Ticks;
                    if (now - lastBadLogTicks > 10 * TimeSpan.TicksPerSecond)
                    {
                        lastBadLogTicks = now;
                        Write("Listen: could not decode a packet from " + ((IPEndPoint)from).Address + " (" + ex.Message + "). Is it Opus audio?");
                    }
                }
            }
        }

        void HandlePacket(byte[] b, int n, string from)
        {
            if (n < 12 || (b[0] >> 6) != 2) return;                 // not RTP version 2
            int pt = b[1] & 0x7F;
            if (pt >= 72 && pt <= 76) return;                       // RTCP on the same port
            int off = 12 + 4 * (b[0] & 0x0F);
            if ((b[0] & 0x10) != 0)                                  // header extension
            {
                if (n < off + 4) return;
                off += 4 + 4 * ((b[off + 2] << 8) | b[off + 3]);
            }
            int end = n;
            if ((b[0] & 0x20) != 0) end -= b[n - 1];                 // padding
            if (end <= off) return;
            ushort seq = (ushort)((b[2] << 8) | b[3]);
            uint id = (uint)((b[8] << 24) | (b[9] << 16) | (b[10] << 8) | b[11]);
            long now = DateTime.UtcNow.Ticks;

            // Follow one sender. Switch only when the current one has been silent for 1 s.
            if (!haveSsrc || (id != ssrc && now - lastLockedTicks > TimeSpan.TicksPerSecond))
            {
                if (haveSsrc) Write("Listen: new sender " + from);
                else Write("Listen: receiving audio from " + from);
                haveSsrc = true;
                ssrc = id;
                haveSeq = false;
                decoder.ResetState();
                senderIp = from;
            }
            if (id != ssrc)
            {
                otherSenderIp = from;
                Interlocked.Exchange(ref otherSenderTicks, now);
                return;
            }
            lastLockedTicks = now;
            senderIp = from;

            if (haveSeq)
            {
                int diff = (short)(seq - expectedSeq);
                if (diff < 0) { Interlocked.Increment(ref late); return; }   // late or duplicate
                if (diff > 0)
                {
                    Interlocked.Add(ref lost, diff);
                    int conceal = Math.Min(diff, 5);                        // up to 100 ms of concealment
                    for (int k = 0; k < conceal; k++)
                    {
                        int size = decoder.LastPacketDuration > 0 ? decoder.LastPacketDuration : 960;
                        int got;
                        try { got = decoder.Decode(null, 0, 0, pcm, 0, size, false); }
                        catch { Array.Clear(pcm, 0, size); got = size; }   // no concealment: insert silence
                        if (got > 0) Push(pcm, got);
                    }
                }
            }
            expectedSeq = (ushort)(seq + 1);
            haveSeq = true;

            int samples = decoder.Decode(b, off, end - off, pcm, 0, pcm.Length, false);
            if (samples > 0) Push(pcm, samples);
            Interlocked.Increment(ref packets);
            Interlocked.Exchange(ref lastPacketTicks, now);
        }

        void Push(short[] src, int count)
        {
            lock (sync)
            {
                for (int i = 0; i < count; i++)
                {
                    float v = src[i] / 32768f;
                    float a = v < 0 ? -v : v;
                    if (a > peakUi) peakUi = a;
                    if (a > peakStat) peakStat = a;
                    if (ringCount == RingSize) { ringRead = (ringRead + 1) % RingSize; ringCount--; }
                    ring[(ringRead + ringCount) % RingSize] = v;
                    ringCount++;
                }
                if (ringCount > MaxSamples)                              // far behind (PC was busy): skip ahead
                {
                    int drop = ringCount - TargetSamples;
                    ringRead = (ringRead + drop) % RingSize;
                    ringCount -= drop;
                }
            }
        }

        // ------------------------------------------------------------------ playback

        void Pull(float[] dst, int count)
        {
            long now = DateTime.UtcNow.Ticks;
            bool recent = now - Interlocked.Read(ref lastPacketTicks) < TimeSpan.TicksPerSecond / 2;
            lock (sync)
            {
                for (int i = 0; i < count; i++)
                {
                    if (!playing)
                    {
                        if (ringCount >= TargetSamples) playing = true;
                        else { dst[i] = 0; continue; }
                    }
                    if (ringCount == 0)
                    {
                        playing = false;
                        if (recent) underruns++;
                        dst[i] = 0;
                        continue;
                    }
                    float v = ring[ringRead];
                    bool advance = true;
                    if (++driftCounter >= 500)                           // gentle clock-drift correction (0.2 %)
                    {
                        driftCounter = 0;
                        if (ringCount > TargetSamples + Tolerance && ringCount > 1)
                        {
                            ringRead = (ringRead + 1) % RingSize;
                            ringCount--;
                            v = ring[ringRead];
                        }
                        else if (ringCount < TargetSamples - Tolerance) advance = false;
                    }
                    if (advance) { ringRead = (ringRead + 1) % RingSize; ringCount--; }
                    dst[i] = v * volume;
                }
            }
        }

        void PlayLoop()
        {
            string lastErr = null;
            DateTime lastErrTime = DateTime.MinValue;
            while (!stop.WaitOne(0))
            {
                try
                {
                    if (deviceId == "null") { DeviceStatus = "No sound (statistics only)"; NullSink(); }
                    else Wasapi.Render(deviceId, Pull, stop, name =>
                    {
                        DeviceStatus = name;
                        Write("Listen: playing on " + name);
                        lastErr = null;
                    });
                }
                catch (Exception ex)
                {
                    string msg = ex is AudioException ? ex.Message : ex.GetType().Name + ": " + ex.Message;
                    DeviceStatus = "Problem: " + msg;
                    if (msg != lastErr || DateTime.UtcNow - lastErrTime > TimeSpan.FromMinutes(1))
                    {
                        Write("Listen: speaker problem: " + msg + ". Trying again every 3 seconds.");
                        lastErr = msg;
                        lastErrTime = DateTime.UtcNow;
                    }
                }
                if (stop.WaitOne(3000)) break;
            }
        }

        /// <summary>Consumes audio in real time without playing it (for tests).</summary>
        void NullSink()
        {
            var buf = new float[480];
            var clock = Stopwatch.StartNew();
            long done = 0;
            while (!stop.WaitOne(5))
            {
                long due = (long)(clock.Elapsed.TotalSeconds * 48000);
                while (done + 480 <= due) { Pull(buf, 480); done += 480; }
            }
        }

        void WriteStats()
        {
            float peak; int buffered;
            lock (sync) { peak = peakStat; peakStat = 0; buffered = ringCount; }
            Write("listen stats: packets " + Interlocked.Read(ref packets) + ", lost " + Interlocked.Read(ref lost) +
                  ", late " + Interlocked.Read(ref late) + ", underruns " + underruns +
                  ", buffer " + (buffered / 48) + " ms, peak " + (peak > 0 ? (20 * Math.Log10(peak)).ToString("0.0") : "-120") +
                  " dB, from " + senderIp);
        }
    }
}
