using System;
using System.Runtime.InteropServices;

namespace Psmd.Core
{
    public class MasterAudioMetrics
    {
        public double PeakL;
        public double PeakR;
        public double RmsL;
        public double RmsR;
        public double DbL;
        public double DbR;
        public bool ClipL;
        public bool ClipR;
        public double Balance; // -1.0 (Full Left) .. 0.0 (Center) .. +1.0 (Full Right)
        public bool AudioDeviceOpen;
    }

    public class WaveOutAudio : IDisposable
    {
        private const int SampleRate = 44100;
        private const int Channels = 2;
        private const int BufferCount = 12;
        private const int SamplesPerBuffer = 512; // ~11.6 ms per buffer
        public const int MasterScopeSize = 1024;

        private const int WAVE_FORMAT_PCM = 1;
        private const int WHDR_DONE = 0x00000001;
        private const int WHDR_PREPARED = 0x00000002;
        private const int CALLBACK_NULL = 0x00000000;
        private const int WAVE_MAPPER = -1;

        [StructLayout(LayoutKind.Sequential)]
        private struct WAVEFORMATEX
        {
            public ushort wFormatTag;
            public ushort nChannels;
            public uint nSamplesPerSec;
            public uint nAvgBytesPerSec;
            public ushort nBlockAlign;
            public ushort wBitsPerSample;
            public ushort cbSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct WAVEHDR
        {
            public IntPtr lpData;
            public uint dwBufferLength;
            public uint dwBytesRecorded;
            public IntPtr dwUser;
            public uint dwFlags;
            public uint dwLoops;
            public IntPtr lpNext;
            public IntPtr reserved;
        }

        [DllImport("winmm.dll")]
        private static extern int waveOutOpen(out IntPtr phwo, int uDeviceID, ref WAVEFORMATEX lpFormat, IntPtr dwCallback, IntPtr dwInstance, int fdwOpen);

        [DllImport("winmm.dll")]
        private static extern int waveOutClose(IntPtr hwo);

        [DllImport("winmm.dll")]
        private static extern int waveOutReset(IntPtr hwo);

        [DllImport("winmm.dll")]
        private static extern int waveOutPrepareHeader(IntPtr hwo, IntPtr lpWaveOutHdr, int uSize);

        [DllImport("winmm.dll")]
        private static extern int waveOutUnprepareHeader(IntPtr hwo, IntPtr lpWaveOutHdr, int uSize);

        [DllImport("winmm.dll")]
        private static extern int waveOutWrite(IntPtr hwo, IntPtr lpWaveOutHdr, int uSize);

        private IntPtr _hWaveOut = IntPtr.Zero;
        private readonly IntPtr[] _hdrPtrs = new IntPtr[BufferCount];
        private readonly IntPtr[] _dataPtrs = new IntPtr[BufferCount];
        private readonly short[][] _managedBufs = new short[BufferCount][];
        private readonly int _dwFlagsOffset;
        private int _nextBuffer = 0;
        private bool _initialized = false;
        private bool _disposed = false;

        public int BuffersWritten { get; private set; }
        public int BuffersDropped { get; private set; }
        public int LastWaveError { get; private set; }

        private readonly short[] _accumBuf = new short[SamplesPerBuffer * 2];
        private int _accumIndex = 0;

        // Master scope ring buffer
        private readonly float[] _masterScopeL = new float[MasterScopeSize];
        private readonly float[] _masterScopeR = new float[MasterScopeSize];
        private int _scopeWritePos = 0;
        private readonly object _scopeLock = new object();
        private readonly object _waveLock = new object();

        // Metrics
        private double _peakL = 0.0;
        private double _peakR = 0.0;
        private double _rmsSqL = 0.0;
        private double _rmsSqR = 0.0;
        private int _clipHoldL = 0;
        private int _clipHoldR = 0;

        public float MasterVolume = 1.0f;
        public bool Muted = false;

        public WaveOutAudio()
        {
            _dwFlagsOffset = Marshal.OffsetOf(typeof(WAVEHDR), "dwFlags").ToInt32();
            TryOpenDevice();
        }

        public bool IsOpen { get { return _initialized; } }

        private void TryOpenDevice()
        {
            try
            {
                WAVEFORMATEX fmt = new WAVEFORMATEX();
                fmt.wFormatTag = WAVE_FORMAT_PCM;
                fmt.nChannels = Channels;
                fmt.nSamplesPerSec = SampleRate;
                fmt.wBitsPerSample = 16;
                fmt.nBlockAlign = (ushort)(Channels * 2);
                fmt.nAvgBytesPerSec = (uint)(SampleRate * fmt.nBlockAlign);
                fmt.cbSize = 0;

                int res = waveOutOpen(out _hWaveOut, WAVE_MAPPER, ref fmt, IntPtr.Zero, IntPtr.Zero, CALLBACK_NULL);
                if (res != 0 || _hWaveOut == IntPtr.Zero)
                {
                    _initialized = false;
                    return;
                }

                int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
                int byteLen = SamplesPerBuffer * Channels * 2;

                for (int i = 0; i < BufferCount; i++)
                {
                    _managedBufs[i] = new short[SamplesPerBuffer * Channels];
                    _dataPtrs[i] = Marshal.AllocHGlobal(byteLen);
                    _hdrPtrs[i] = Marshal.AllocHGlobal(hdrSize);

                    WAVEHDR hdr = new WAVEHDR();
                    hdr.lpData = _dataPtrs[i];
                    hdr.dwBufferLength = (uint)byteLen;
                    hdr.dwFlags = 0;
                    Marshal.StructureToPtr(hdr, _hdrPtrs[i], false);

                    waveOutPrepareHeader(_hWaveOut, _hdrPtrs[i], hdrSize);
                    // Mark initially ready by setting WHDR_DONE in dwFlags only
                    int fl = Marshal.ReadInt32(_hdrPtrs[i], _dwFlagsOffset);
                    Marshal.WriteInt32(_hdrPtrs[i], _dwFlagsOffset, fl | WHDR_DONE);
                }

                _initialized = true;
            }
            catch
            {
                _initialized = false;
            }
        }

        public void PushSample(double left, double right)
        {
            float vol = Muted ? 0.0f : MasterVolume;
            double l = left * vol;
            double r = right * vol;

            // Clip check
            if (Math.Abs(l) >= 0.99) _clipHoldL = 22050;
            else if (_clipHoldL > 0) _clipHoldL--;

            if (Math.Abs(r) >= 0.99) _clipHoldR = 22050;
            else if (_clipHoldR > 0) _clipHoldR--;

            if (l > 1.0) l = 1.0; else if (l < -1.0) l = -1.0;
            if (r > 1.0) r = 1.0; else if (r < -1.0) r = -1.0;

            // Update peak & RMS
            double absL = Math.Abs(l);
            double absR = Math.Abs(r);
            _peakL = (absL > _peakL) ? absL : (_peakL * 0.9992);
            _peakR = (absR > _peakR) ? absR : (_peakR * 0.9992);
            _rmsSqL = _rmsSqL * 0.995 + (l * l) * 0.005;
            _rmsSqR = _rmsSqR * 0.995 + (r * r) * 0.005;

            lock (_scopeLock)
            {
                _masterScopeL[_scopeWritePos] = (float)l;
                _masterScopeR[_scopeWritePos] = (float)r;
                _scopeWritePos = (_scopeWritePos + 1) & (MasterScopeSize - 1);
            }

            if (!_initialized) return;

            lock (_waveLock)
            {
                _accumBuf[_accumIndex++] = (short)(l * 32767.0);
                _accumBuf[_accumIndex++] = (short)(r * 32767.0);

                if (_accumIndex >= _accumBuf.Length)
                {
                    FlushAccumBuffer();
                    _accumIndex = 0;
                }
            }
        }

        public int GetQueuedBufferCount()
        {
            if (!_initialized || _hWaveOut == IntPtr.Zero) return 0;
            int queued = 0;
            lock (_waveLock)
            {
                for (int i = 0; i < BufferCount; i++)
                {
                    int flags = Marshal.ReadInt32(_hdrPtrs[i], _dwFlagsOffset);
                    if ((flags & WHDR_DONE) == 0) queued++;
                }
            }
            return queued;
        }

        private void FlushAccumBuffer()
        {
            if (!_initialized || _hWaveOut == IntPtr.Zero) return;

            int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
            for (int attempt = 0; attempt < BufferCount; attempt++)
            {
                int idx = (_nextBuffer + attempt) % BufferCount;
                int flags = Marshal.ReadInt32(_hdrPtrs[idx], _dwFlagsOffset);
                if ((flags & WHDR_DONE) != 0)
                {
                    Marshal.Copy(_accumBuf, 0, _dataPtrs[idx], _accumBuf.Length);
                    Marshal.WriteInt32(_hdrPtrs[idx], _dwFlagsOffset, flags & ~WHDR_DONE);
                    int res = waveOutWrite(_hWaveOut, _hdrPtrs[idx], hdrSize);
                    LastWaveError = res;
                    if (res == 0) BuffersWritten++;
                    _nextBuffer = (idx + 1) % BufferCount;
                    return;
                }
            }
            BuffersDropped++;
        }

        public void ResetPlayback()
        {
            lock (_waveLock)
            {
                _accumIndex = 0;
                if (_initialized && _hWaveOut != IntPtr.Zero)
                {
                    waveOutReset(_hWaveOut);
                    for (int i = 0; i < BufferCount; i++)
                    {
                        int flags = Marshal.ReadInt32(_hdrPtrs[i], _dwFlagsOffset);
                        Marshal.WriteInt32(_hdrPtrs[i], _dwFlagsOffset, flags | WHDR_DONE);
                    }
                }
            }
        }

        public void CopyMasterScope(float[] destL, float[] destR)
        {
            lock (_scopeLock)
            {
                int pos = _scopeWritePos;
                if (destL != null)
                {
                    int len = Math.Min(destL.Length, MasterScopeSize);
                    for (int i = 0; i < len; i++)
                        destL[i] = _masterScopeL[(pos - len + i + MasterScopeSize) & (MasterScopeSize - 1)];
                }
                if (destR != null)
                {
                    int len = Math.Min(destR.Length, MasterScopeSize);
                    for (int i = 0; i < len; i++)
                        destR[i] = _masterScopeR[(pos - len + i + MasterScopeSize) & (MasterScopeSize - 1)];
                }
            }
        }

        public MasterAudioMetrics GetMetrics()
        {
            MasterAudioMetrics m = new MasterAudioMetrics();
            m.PeakL = _peakL;
            m.PeakR = _peakR;
            m.RmsL = Math.Sqrt(_rmsSqL);
            m.RmsR = Math.Sqrt(_rmsSqR);
            m.DbL = (m.RmsL > 1e-5) ? Math.Max(-60.0, 20.0 * Math.Log10(m.RmsL)) : -60.0;
            m.DbR = (m.RmsR > 1e-5) ? Math.Max(-60.0, 20.0 * Math.Log10(m.RmsR)) : -60.0;
            m.ClipL = _clipHoldL > 0;
            m.ClipR = _clipHoldR > 0;
            double total = m.RmsL + m.RmsR;
            m.Balance = (total > 1e-4) ? ((m.RmsR - m.RmsL) / total) : 0.0;
            m.AudioDeviceOpen = _initialized;
            return m;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            lock (_waveLock)
            {
                if (_initialized && _hWaveOut != IntPtr.Zero)
                {
                    try
                    {
                        waveOutReset(_hWaveOut);
                        int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
                        for (int i = 0; i < BufferCount; i++)
                        {
                            if (_hdrPtrs[i] != IntPtr.Zero)
                                waveOutUnprepareHeader(_hWaveOut, _hdrPtrs[i], hdrSize);
                        }
                        waveOutClose(_hWaveOut);
                    }
                    catch { }
                    _hWaveOut = IntPtr.Zero;
                }
                for (int i = 0; i < BufferCount; i++)
                {
                    if (_hdrPtrs[i] != IntPtr.Zero) { Marshal.FreeHGlobal(_hdrPtrs[i]); _hdrPtrs[i] = IntPtr.Zero; }
                    if (_dataPtrs[i] != IntPtr.Zero) { Marshal.FreeHGlobal(_dataPtrs[i]); _dataPtrs[i] = IntPtr.Zero; }
                }
                _initialized = false;
            }
        }
    }
}
