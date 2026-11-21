using System;
using System.Diagnostics;
using System.Threading;

namespace XlationEncoder
{
    /// <summary>1 kHz beeps (0.5 s on, 0.5 s off) for testing receivers without a microphone.</summary>
    static class ToneSource
    {
        public static void Run(Action<float[], int> sink, WaitHandle stop)
        {
            const int Block = 480;                 // 10 ms
            const int Rate = 48000;
            var buf = new float[Block];
            var clock = Stopwatch.StartNew();
            long produced = 0;
            double phase = 0, step = 2 * Math.PI * 1000.0 / Rate;
            while (!stop.WaitOne(0))
            {
                long due = (long)(clock.Elapsed.TotalSeconds * Rate);
                if (due - produced > Rate) produced = due - Block;   // PC was busy or asleep: skip ahead
                while (produced + Block <= due)
                {
                    for (int i = 0; i < Block; i++)
                    {
                        long t = (produced + i) % Rate;
                        double env = t < Rate / 2 ? Math.Min(1.0, Math.Min(t, Rate / 2 - t) / 240.0) : 0.0;  // 5 ms fades
                        buf[i] = (float)(0.03 * env * Math.Sin(phase));
                        phase += step;
                        if (phase > 2 * Math.PI) phase -= 2 * Math.PI;
                    }
                    sink(buf, Block);
                    produced += Block;
                }
                stop.WaitOne(5);
            }
        }
    }

    /// <summary>
    /// Gain plus a look-ahead peak limiter tuned like the Pi's FFmpeg filter
    /// "volume=3dB,alimiter=level_out=0.8:limit=0.1:release=8000": peaks are held at
    /// the limit (0.1), then the result is raised by 1/limit and multiplied by 0.8.
    /// Similar sound, not bit-identical to FFmpeg.
    /// </summary>
    sealed class AudioProcessor
    {
        const float Limit = 0.1f;
        const float LevelOut = 0.8f;
        const int Lookahead = 240;                 // 5 ms at 48 kHz
        const int Size = Lookahead + 1;
        const double ReleaseSeconds = 8.0;
        const float AttackCoef = 0.0206f;          // about 1 ms time constant

        readonly float preGain;
        readonly bool limiterOn;
        readonly float[] delay = new float[Size];
        readonly float[] absRing = new float[Size];
        readonly long[] dq = new long[Size];       // indices of window samples, |x| decreasing
        int dqHead, dqCount;
        long index;
        float gain = 1f, releaseStep;

        public AudioProcessor(double gainDb, bool limiter)
        {
            preGain = (float)Math.Pow(10.0, gainDb / 20.0);
            limiterOn = limiter;
        }

        public float Process(float x)
        {
            x *= preGain;
            if (!limiterOn) return x > 1f ? 1f : (x < -1f ? -1f : x);

            // sliding-window peak over the newest Size samples (monotonic deque)
            while (dqCount > 0 && dq[dqHead] <= index - Size) { dqHead = (dqHead + 1) % Size; dqCount--; }
            int slot = (int)(index % Size);
            float ax = x < 0 ? -x : x;
            delay[slot] = x;
            absRing[slot] = ax;
            while (dqCount > 0)
            {
                int back = (dqHead + dqCount - 1) % Size;
                if (absRing[(int)(dq[back] % Size)] > ax) break;
                dqCount--;
            }
            dq[(dqHead + dqCount) % Size] = index;
            dqCount++;
            float peak = absRing[(int)(dq[dqHead] % Size)];
            float delayed = delay[(int)((index + 1) % Size)];   // sample from Lookahead samples ago
            index++;

            float target = peak > Limit ? Limit / peak : 1f;
            if (target < gain)
            {
                gain += (target - gain) * AttackCoef;
                releaseStep = (float)((1.0 - target) / (48000.0 * ReleaseSeconds));
            }
            else
            {
                gain = Math.Min(target, gain + releaseStep);
            }

            float y = delayed * gain;
            if (y > Limit) y = Limit; else if (y < -Limit) y = -Limit;
            return y * (LevelOut / Limit);
        }
    }
}
