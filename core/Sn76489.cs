using System;

namespace Psmd.Core
{
    public class PsgChannelStatus
    {
        public int ChannelIndex;
        public string Name;
        public int ToneRegister;
        public int VolumeReg;
        public double FrequencyHz;
        public string NoteName;
        public bool IsWhiteNoise;
        public double LevelNormalized;
        public bool Muted;
        public bool Solo;
    }

    public class Sn76489
    {
        private const double PsgClockNtsc = 3579545.0;
        private const double PsgClockPal = 3546894.0;
        private const double SampleRate = 44100.0;

        public bool IsPal = false;

        private readonly int[] _toneReg = new int[4];
        private readonly int[] _volReg = new int[4];
        private readonly double[] _counter = new double[4];
        private readonly int[] _polarity = new int[4];
        private readonly double[] _volTable = new double[16];
        private readonly double[] _tickAccum = new double[4];

        private ushort _lfsr = 0x8000;
        private int _latchedReg = 0; // 0..7 (reg = ch*2 + isVol)
        private double _clockRemainder = 0.0;

        // Per-channel oscilloscope buffers
        public const int ScopeBufferSize = 512;
        private readonly float[][] _scopeBuffers = new float[4][];
        private int _scopeWritePos = 0;

        // Channel mute / solo
        private readonly bool[] _muted = new bool[4];
        private readonly bool[] _solo = new bool[4];
        private readonly double[] _peakLevel = new double[4];
        private readonly byte[] _visTrigger = new byte[4];

        public byte NoiseCtrlReg { get { return (byte)(_toneReg[3] & 0x07); } }

        private static readonly string[] NoteNames = new string[]
        {
            "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"
        };

        public Sn76489()
        {
            for (int i = 0; i < 15; i++)
            {
                _volTable[i] = Math.Pow(10.0, -0.1 * i);
            }
            _volTable[15] = 0.0;

            for (int c = 0; c < 4; c++)
            {
                _scopeBuffers[c] = new float[ScopeBufferSize];
            }
            Reset();
        }

        public void Reset()
        {
            for (int i = 0; i < 4; i++)
            {
                _toneReg[i] = 0;
                _volReg[i] = 15;
                _counter[i] = 1.0;
                _polarity[i] = 1;
                _peakLevel[i] = 0.0;
                _tickAccum[i] = 0.0;
                _visTrigger[i] = 0;
                Array.Clear(_scopeBuffers[i], 0, ScopeBufferSize);
            }
            _lfsr = 0x8000;
            _latchedReg = 0;
            _clockRemainder = 0.0;
            _scopeWritePos = 0;
        }

        public void SetMute(int ch, bool mute)
        {
            if (ch >= 0 && ch < 4) _muted[ch] = mute;
        }

        public void SetSolo(int ch, bool solo)
        {
            if (ch >= 0 && ch < 4) _solo[ch] = solo;
        }

        public bool GetMute(int ch) { return (ch >= 0 && ch < 4) ? _muted[ch] : false; }
        public bool GetSolo(int ch) { return (ch >= 0 && ch < 4) ? _solo[ch] : false; }

        public void Write(byte data)
        {
            if ((data & 0x80) != 0)
            {
                int ch = (data >> 5) & 0x03;
                int isVol = (data >> 4) & 0x01;
                _latchedReg = (ch << 1) | isVol;
                int low4 = data & 0x0F;

                if (isVol != 0)
                {
                    if (low4 < 15 && (_volReg[ch] == 15 || (_volReg[ch] - low4) >= 2))
                    {
                        _visTrigger[ch] = 1;
                    }
                    _volReg[ch] = low4;
                }
                else
                {
                    if (ch == 3)
                    {
                        _toneReg[3] = low4 & 0x07;
                        _lfsr = 0x8000;
                        if (_volReg[3] < 15) _visTrigger[3] = 1;
                    }
                    else
                    {
                        _toneReg[ch] = (_toneReg[ch] & 0x3F0) | low4;
                    }
                }
            }
            else
            {
                int ch = _latchedReg >> 1;
                int isVol = _latchedReg & 1;
                int low6 = data & 0x3F;

                if (isVol != 0)
                {
                    int newVol = low6 & 0x0F;
                    if (newVol < 15 && (_volReg[ch] == 15 || (_volReg[ch] - newVol) >= 2))
                    {
                        _visTrigger[ch] = 1;
                    }
                    _volReg[ch] = newVol;
                }
                else
                {
                    if (ch == 3)
                    {
                        _toneReg[3] = low6 & 0x07;
                        _lfsr = 0x8000;
                        if (_volReg[3] < 15) _visTrigger[3] = 1;
                    }
                    else
                    {
                        _toneReg[ch] = (_toneReg[ch] & 0x00F) | (low6 << 4);
                    }
                }
            }
        }

        public void StepSample(out double outLeft, out double outRight)
        {
            double psgClock = IsPal ? PsgClockPal : PsgClockNtsc;
            double ticksPerSample = (psgClock / 16.0) / SampleRate;
            _clockRemainder += ticksPerSample;
            int ticks = (int)_clockRemainder;
            if (ticks < 1) ticks = 1;
            _clockRemainder -= ticks;

            _tickAccum[0] = 0.0;
            _tickAccum[1] = 0.0;
            _tickAccum[2] = 0.0;
            _tickAccum[3] = 0.0;

            // Advance tone and noise counters with boxcar averaging across ticks
            for (int t = 0; t < ticks; t++)
            {
                for (int c = 0; c < 3; c++)
                {
                    if (_toneReg[c] <= 1)
                    {
                        _polarity[c] = 1;
                    }
                    else
                    {
                        _counter[c] -= 1.0;
                        if (_counter[c] <= 0.0)
                        {
                            _counter[c] += _toneReg[c];
                            _polarity[c] = -_polarity[c];
                        }
                    }
                    _tickAccum[c] += _polarity[c];
                }

                // Noise channel (Sega 16-bit LFSR, taps 0x0009 -> bit 15)
                _counter[3] -= 1.0;
                if (_counter[3] <= 0.0)
                {
                    int nType = _toneReg[3] & 0x03;
                    int reload;
                    if (nType == 0) reload = 0x10;
                    else if (nType == 1) reload = 0x20;
                    else if (nType == 2) reload = 0x40;
                    else reload = (_toneReg[2] > 1) ? _toneReg[2] : 0x10;

                    _counter[3] += reload;
                    _polarity[3] = -_polarity[3];

                    if (_polarity[3] > 0)
                    {
                        bool white = (_toneReg[3] & 0x04) != 0;
                        int feedback = white ? ((_lfsr ^ (_lfsr >> 3)) & 1) : (_lfsr & 1);
                        _lfsr = (ushort)((_lfsr >> 1) | (feedback << 15));
                    }
                }
                _tickAccum[3] += ((_lfsr & 1) != 0) ? 0.5 : -0.5;
            }

            bool anySolo = _solo[0] || _solo[1] || _solo[2] || _solo[3];
            double mix = 0.0;
            double invTicks = 1.0 / ticks;

            for (int c = 0; c < 4; c++)
            {
                double pol = _tickAccum[c] * invTicks;
                double vol = _volTable[_volReg[c]];
                double val = pol * vol;

                _scopeBuffers[c][_scopeWritePos] = (float)val;

                double absVal = Math.Abs(val);
                if (absVal > _peakLevel[c])
                    _peakLevel[c] = absVal;
                else
                    _peakLevel[c] *= 0.9985;

                bool audible = !_muted[c] && (!anySolo || _solo[c]);
                if (audible)
                {
                    mix += val;
                }
            }

            _scopeWritePos = (_scopeWritePos + 1) & (ScopeBufferSize - 1);

            double scaled = mix * 0.065;
            outLeft = scaled;
            outRight = scaled;
        }

        public void CopyScopeBuffer(int channel, float[] dest)
        {
            if (channel < 0 || channel >= 4 || dest == null) return;
            int len = Math.Min(dest.Length, ScopeBufferSize);
            int pos = _scopeWritePos;
            float[] src = _scopeBuffers[channel];
            for (int i = 0; i < len; i++)
            {
                dest[i] = src[(pos - len + i + ScopeBufferSize) & (ScopeBufferSize - 1)];
            }
        }

        public PsgChannelStatus GetChannelStatus(int ch)
        {
            double psgClock = IsPal ? PsgClockPal : PsgClockNtsc;
            PsgChannelStatus st = new PsgChannelStatus();
            st.ChannelIndex = ch;
            st.Name = (ch < 3) ? string.Format("PSG Tone {0}", ch + 1) : "PSG Noise";
            st.ToneRegister = _toneReg[ch];
            st.VolumeReg = _volReg[ch];
            st.IsWhiteNoise = (ch == 3) && ((_toneReg[3] & 0x04) != 0);
            st.LevelNormalized = Math.Min(1.0, _peakLevel[ch]);
            st.Muted = _muted[ch];
            st.Solo = _solo[ch];

            if (ch < 3)
            {
                if (_toneReg[ch] > 1)
                {
                    st.FrequencyHz = psgClock / (32.0 * _toneReg[ch]);
                    st.NoteName = FreqToNote(st.FrequencyHz);
                }
                else
                {
                    st.FrequencyHz = 0.0;
                    st.NoteName = "---";
                }
            }
            else
            {
                int nType = _toneReg[3] & 0x03;
                int div = (nType == 0) ? 0x10 : (nType == 1) ? 0x20 : (nType == 2) ? 0x40 : Math.Max(1, _toneReg[2]);
                st.FrequencyHz = psgClock / (32.0 * div);
                st.NoteName = st.IsWhiteNoise ? "White" : "Period";
            }
            return st;
        }

        public void ClearVisTriggers()
        {
            for (int c = 0; c < 4; c++) _visTrigger[c] = 0;
        }

        public void GetVisChannelData(
            int ch,
            out float freqHz,
            out ushort period,
            out byte volume,
            out byte volReg,
            out byte active,
            out byte trigger,
            out byte noiseMode,
            out byte chFlags)
        {
            double psgClock = IsPal ? PsgClockPal : PsgClockNtsc;
            double lvl = _peakLevel[ch];
            if (lvl < 0.0) lvl = 0.0; else if (lvl > 1.0) lvl = 1.0;

            period = (ushort)(_toneReg[ch] & 0x3FF);
            volume = (byte)(lvl * 255.0 + 0.5);
            volReg = (byte)(_volReg[ch] & 0x0F);
            active = (byte)((_volReg[ch] < 15 && lvl > 0.004) ? 1 : 0);

            bool isNoise = (ch == 3);
            bool isWhite = isNoise && ((_toneReg[3] & 0x04) != 0);
            noiseMode = isNoise ? (byte)(_toneReg[3] & 0x07) : (byte)0;

            if (!isNoise)
            {
                freqHz = (_toneReg[ch] > 1) ? (float)(psgClock / (32.0 * _toneReg[ch])) : 0.0f;
            }
            else
            {
                int nType = _toneReg[3] & 0x03;
                int div = (nType == 0) ? 0x10 : (nType == 1) ? 0x20 : (nType == 2) ? 0x40 : Math.Max(1, _toneReg[2]);
                freqHz = (float)(psgClock / (32.0 * div));
            }

            byte rawTrig = _visTrigger[ch];
            _visTrigger[ch] = 0;
            trigger = (byte)((rawTrig != 0 && active != 0 && volume > 2 && !_muted[ch]) ? 1 : 0);

            int flags = 0;
            if (isNoise) flags |= 1;
            if (isWhite) flags |= 2;
            if (_muted[ch]) flags |= 4;
            if (_solo[ch]) flags |= 8;
            chFlags = (byte)flags;
        }

        public static string FreqToNote(double hz)
        {
            if (hz < 16.0 || hz > 20000.0) return "---";
            double midi = 69.0 + 12.0 * Math.Log(hz / 440.0, 2.0);
            int noteNum = (int)Math.Round(midi);
            if (noteNum < 0 || noteNum > 127) return "---";
            int oct = (noteNum / 12) - 1;
            int idx = noteNum % 12;
            return string.Format("{0}{1}", NoteNames[idx], oct);
        }
    }
}
