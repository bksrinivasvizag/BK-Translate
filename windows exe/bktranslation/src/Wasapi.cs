using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace XlationEncoder
{
    sealed class AudioDevice
    {
        public string Id;
        public string Name;
        public bool Missing;     // saved device that is not plugged in right now
        public override string ToString() { return Missing ? Name + "   (not connected - waiting for it)" : Name; }
    }

    sealed class AudioException : Exception
    {
        public AudioException(string message) : base(message) { }
    }

    /// <summary>
    /// Microphone capture and speaker playback with the Windows audio system (WASAPI, shared mode).
    /// Windows converts between the device's own format and 48 kHz mono float for us.
    /// </summary>
    static class Wasapi
    {
        const int DEVICE_STATE_ACTIVE = 1;
        const uint CLSCTX_ALL = 0x17;
        const uint AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM = 0x80000000;
        const uint AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY = 0x08000000;
        const uint AUDCLNT_BUFFERFLAGS_SILENT = 0x2;
        const long CaptureBuffer100ns = 2000000;   // 200 ms
        const long RenderBuffer100ns = 500000;     // 50 ms

        static readonly Guid IID_IAudioClient = new Guid("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2");
        static readonly Guid IID_IAudioCaptureClient = new Guid("C8ADBD64-E71E-48A0-A4DE-185C395CD317");
        static readonly Guid IID_IAudioRenderClient = new Guid("F294ACFC-3146-4483-A7BF-ADDCA7C260E2");
        static readonly Guid PKEY_Device_FriendlyName_fmtid = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0");

        public static List<AudioDevice> ListMicrophones(out string defaultId) { return ListDevices(EDataFlow.Capture, out defaultId); }
        public static List<AudioDevice> ListSpeakers(out string defaultId) { return ListDevices(EDataFlow.Render, out defaultId); }

        static List<AudioDevice> ListDevices(EDataFlow flow, out string defaultId)
        {
            var list = new List<AudioDevice>();
            defaultId = null;
            IMMDeviceEnumerator en = null;
            IMMDeviceCollection col = null;
            try
            {
                en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
                IMMDevice def;
                if (en.GetDefaultAudioEndpoint(flow, ERole.Console, out def) == 0 && def != null)
                {
                    string id;
                    if (def.GetId(out id) == 0) defaultId = id;
                    Release(def);
                }
                Check(en.EnumAudioEndpoints(flow, DEVICE_STATE_ACTIVE, out col), "list audio devices");
                uint count;
                Check(col.GetCount(out count), "list audio devices");
                for (uint i = 0; i < count; i++)
                {
                    IMMDevice dev;
                    if (col.Item(i, out dev) != 0 || dev == null) continue;
                    try
                    {
                        string id;
                        if (dev.GetId(out id) == 0) list.Add(new AudioDevice { Id = id, Name = GetName(dev) });
                    }
                    finally { Release(dev); }
                }
            }
            finally
            {
                Release(col);
                Release(en);
            }
            list.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));
            return list;
        }

        static IMMDevice OpenDevice(IMMDeviceEnumerator en, EDataFlow flow, string deviceId, string what, out string name)
        {
            IMMDevice dev;
            int hr = string.IsNullOrEmpty(deviceId)
                ? en.GetDefaultAudioEndpoint(flow, ERole.Console, out dev)
                : en.GetDevice(deviceId, out dev);
            if (hr != 0 || dev == null)
                throw new AudioException(string.IsNullOrEmpty(deviceId)
                    ? "no " + what + " is connected to this PC"
                    : "the selected " + what + " was not found (unplugged?)");
            uint state;
            if (dev.GetState(out state) != 0 || state != DEVICE_STATE_ACTIVE)
            {
                Release(dev);
                throw new AudioException("the selected " + what + " is unplugged or disabled");
            }
            name = GetName(dev);
            return dev;
        }

        static IntPtr FloatMono48k()
        {
            // WAVEFORMATEX: IEEE float, 1 channel, 48000 Hz, 32 bits
            IntPtr fmt = Marshal.AllocHGlobal(18);
            Marshal.WriteInt16(fmt, 0, 3);
            Marshal.WriteInt16(fmt, 2, 1);
            Marshal.WriteInt32(fmt, 4, 48000);
            Marshal.WriteInt32(fmt, 8, 48000 * 4);
            Marshal.WriteInt16(fmt, 12, 4);
            Marshal.WriteInt16(fmt, 14, 32);
            Marshal.WriteInt16(fmt, 16, 0);
            return fmt;
        }

        /// <summary>
        /// Captures until <paramref name="stop"/> is set. Throws AudioException if the
        /// microphone is missing, disconnected or blocked.
        /// </summary>
        public static void Capture(string deviceId, Action<float[], int> sink, WaitHandle stop, Action<string> started)
        {
            IMMDeviceEnumerator en = null;
            IMMDevice dev = null;
            IAudioClient client = null;
            IAudioCaptureClient cap = null;
            IntPtr fmt = IntPtr.Zero;
            try
            {
                en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
                string name;
                dev = OpenDevice(en, EDataFlow.Capture, deviceId, "microphone", out name);
                Guid iid = IID_IAudioClient;
                object o;
                Check(dev.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out o), "open the microphone");
                client = (IAudioClient)o;
                fmt = FloatMono48k();
                Check(client.Initialize(0, AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                    CaptureBuffer100ns, 0, fmt, IntPtr.Zero), "start the microphone");
                Guid iidCap = IID_IAudioCaptureClient;
                Check(client.GetService(ref iidCap, out o), "start the microphone");
                cap = (IAudioCaptureClient)o;
                Check(client.Start(), "start the microphone");
                if (started != null) started(name);

                float[] buf = new float[4800];
                while (!stop.WaitOne(10))
                {
                    while (true)
                    {
                        uint next;
                        Check(cap.GetNextPacketSize(out next), "read the microphone");
                        if (next == 0) break;
                        IntPtr data; uint frames, flags; ulong devicePos, qpcPos;
                        Check(cap.GetBuffer(out data, out frames, out flags, out devicePos, out qpcPos), "read the microphone");
                        int n = (int)frames;
                        if (n > buf.Length) buf = new float[n];
                        if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || data == IntPtr.Zero) Array.Clear(buf, 0, n);
                        else Marshal.Copy(data, buf, 0, n);
                        Check(cap.ReleaseBuffer(frames), "read the microphone");
                        if (n > 0) sink(buf, n);
                    }
                }
                client.Stop();
            }
            finally
            {
                if (fmt != IntPtr.Zero) Marshal.FreeHGlobal(fmt);
                Release(cap);
                Release(client);
                Release(dev);
                Release(en);
            }
        }

        /// <summary>
        /// Plays until <paramref name="stop"/> is set. <paramref name="fill"/> is asked for
        /// 48 kHz mono samples whenever the device has room. Throws AudioException on errors.
        /// </summary>
        public static void Render(string deviceId, Action<float[], int> fill, WaitHandle stop, Action<string> started)
        {
            IMMDeviceEnumerator en = null;
            IMMDevice dev = null;
            IAudioClient client = null;
            IAudioRenderClient render = null;
            IntPtr fmt = IntPtr.Zero;
            try
            {
                en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
                string name;
                dev = OpenDevice(en, EDataFlow.Render, deviceId, "speaker or headphones", out name);
                Guid iid = IID_IAudioClient;
                object o;
                Check(dev.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out o), "open the speakers");
                client = (IAudioClient)o;
                fmt = FloatMono48k();
                Check(client.Initialize(0, AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                    RenderBuffer100ns, 0, fmt, IntPtr.Zero), "start the speakers");
                uint bufferFrames;
                Check(client.GetBufferSize(out bufferFrames), "start the speakers");
                Guid iidRender = IID_IAudioRenderClient;
                Check(client.GetService(ref iidRender, out o), "start the speakers");
                render = (IAudioRenderClient)o;

                IntPtr data;
                Check(render.GetBuffer(bufferFrames, out data), "start the speakers");
                Check(render.ReleaseBuffer(bufferFrames, AUDCLNT_BUFFERFLAGS_SILENT), "start the speakers");
                Check(client.Start(), "start the speakers");
                if (started != null) started(name);

                float[] buf = new float[bufferFrames];
                while (!stop.WaitOne(5))
                {
                    uint padding;
                    Check(client.GetCurrentPadding(out padding), "play audio");
                    int room = (int)(bufferFrames - padding);
                    if (room <= 0) continue;
                    Check(render.GetBuffer((uint)room, out data), "play audio");
                    fill(buf, room);
                    Marshal.Copy(buf, 0, data, room);
                    Check(render.ReleaseBuffer((uint)room, 0), "play audio");
                }
                client.Stop();
            }
            finally
            {
                if (fmt != IntPtr.Zero) Marshal.FreeHGlobal(fmt);
                Release(render);
                Release(client);
                Release(dev);
                Release(en);
            }
        }

        static string GetName(IMMDevice dev)
        {
            IPropertyStore ps = null;
            try
            {
                if (dev.OpenPropertyStore(0, out ps) != 0 || ps == null) return "(unknown device)";
                var key = new PropertyKey { fmtid = PKEY_Device_FriendlyName_fmtid, pid = 14 };
                PropVariant pv;
                if (ps.GetValue(ref key, out pv) != 0) return "(unknown device)";
                try
                {
                    return pv.vt == 31 && pv.ptr != IntPtr.Zero ? Marshal.PtrToStringUni(pv.ptr) : "(unknown device)";
                }
                finally { PropVariantClear(ref pv); }
            }
            catch { return "(unknown device)"; }
            finally { Release(ps); }
        }

        static void Check(int hr, string what)
        {
            if (hr >= 0) return;
            throw new AudioException("could not " + what + ": " + Describe(hr));
        }

        static string Describe(int hr)
        {
            switch ((uint)hr)
            {
                case 0x88890004: return "the audio device was disconnected";
                case 0x8889000A: return "another program is using the audio device in exclusive mode";
                case 0x88890008: return "the audio device does not support the needed format";
                case 0x80070005: return "Windows blocked access (Settings > Privacy & security > Microphone: turn on 'Let desktop apps access your microphone')";
                case 0x80070490: return "the audio device was not found (unplugged?)";
                default: return "error 0x" + hr.ToString("X8");
            }
        }

        static void Release(object o)
        {
            if (o != null && Marshal.IsComObject(o)) Marshal.ReleaseComObject(o);
        }

        [DllImport("ole32.dll")]
        static extern int PropVariantClear(ref PropVariant pvar);
    }

    // ---------------- COM interop declarations (Windows Core Audio) ----------------

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumeratorCom { }

    enum EDataFlow { Render = 0, Capture = 1, All = 2 }
    enum ERole { Console = 0, Multimedia = 1, Communications = 2 }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(EDataFlow dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(EDataFlow dataFlow, ERole role, out IMMDevice endpoint);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr client);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr client);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, uint clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object instance);
        [PreserveSig] int OpenPropertyStore(int stgmAccess, out IPropertyStore properties);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out uint state);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioClient
    {
        [PreserveSig] int Initialize(int shareMode, uint streamFlags, long bufferDuration, long periodicity, IntPtr format, IntPtr audioSessionGuid);
        [PreserveSig] int GetBufferSize(out uint bufferFrames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint paddingFrames);
        [PreserveSig] int IsFormatSupported(int shareMode, IntPtr format, out IntPtr closestMatch);
        [PreserveSig] int GetMixFormat(out IntPtr deviceFormat);
        [PreserveSig] int GetDevicePeriod(out long defaultPeriod, out long minimumPeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr eventHandle);
        [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }

    [ComImport, Guid("C8ADBD64-E71E-48A0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint framesToRead, out uint flags, out ulong devicePosition, out ulong qpcPosition);
        [PreserveSig] int ReleaseBuffer(uint framesRead);
        [PreserveSig] int GetNextPacketSize(out uint framesInNextPacket);
    }

    [ComImport, Guid("F294ACFC-3146-4483-A7BF-ADDCA7C260E2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioRenderClient
    {
        [PreserveSig] int GetBuffer(uint framesRequested, out IntPtr data);
        [PreserveSig] int ReleaseBuffer(uint framesWritten, uint flags);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey
    {
        public Guid fmtid;
        public int pid;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    struct PropVariant
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr ptr;
    }
}
