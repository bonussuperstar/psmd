using System;

namespace Psmd.Core
{
    public class YmChannelStatus
    {
        public int ChannelIndex;
        public string Name;
        public bool KeyOn;
        public bool IsDac;
        public bool PanL;
        public bool PanR;
        public int Algorithm;
        public int Feedback;
        public int FNum;
        public int Block;
        public double FrequencyHz;
        public string NoteName;
        public double PeakL;
        public double PeakR;
        public bool Muted;
        public bool Solo;
    }

    public class Ym2612
    {
        private const double MasterClockNtsc = 7670453.0;
        private const double MasterClockPal = 7600489.0;
        private const double OutputRate = 44100.0;

        public bool IsPal = false;

        private enum EgState { Off, Attack, Decay, Sustain, Release }

        private class Operator
        {
            public int Dt;       // 0..7
            public int Mul;      // 0..15
            public int Tl;       // 0..127
            public int Rs;       // 0..3
            public int Ar;       // 0..31
            public int Am;       // 0..1
            public int D1r;      // 0..31
            public int D2r;      // 0..31
            public int D1l;      // 0..15 (sustain level)
            public int Rr;       // 0..15
            public int SsgEg;    // 0..15

            public uint PhaseAcc; // 20-bit phase accumulator (0..0xFFFFF)
            public int EnvAtten;  // 10-bit EG attenuation: 0 (0 dB) .. 1023 (silence)
            public EgState State = EgState.Off;
            public bool KeyIsOn;
            public bool SsgInv;

            public void Reset()
            {
                Dt = 0; Mul = 0; Tl = 127; Rs = 0; Ar = 0; Am = 0;
                D1r = 0; D2r = 0; D1l = 0; Rr = 0; SsgEg = 0;
                PhaseAcc = 0;
                EnvAtten = 1023;
                State = EgState.Off;
                KeyIsOn = false;
                SsgInv = false;
            }
        }

        private class Channel
        {
            public readonly Operator[] Ops = new Operator[4];
            public int Algorithm;
            public int Feedback;
            public bool PanL = true;
            public bool PanR = true;
            public int Ams;
            public int Fms;
            public int FNum;
            public int Block;
            public int FNumLatch;
            public int BlockLatch;
            public double FbPrev1;
            public double FbPrev2;

            public Channel()
            {
                for (int i = 0; i < 4; i++) Ops[i] = new Operator();
            }

            public void Reset()
            {
                for (int i = 0; i < 4; i++) Ops[i].Reset();
                Algorithm = 0;
                Feedback = 0;
                PanL = true;
                PanR = true;
                Ams = 0;
                Fms = 0;
                FNum = 0;
                Block = 0;
                FNumLatch = 0;
                BlockLatch = 0;
                FbPrev1 = 0.0;
                FbPrev2 = 0.0;
            }
        }

        private readonly Channel[] _channels = new Channel[6];
        private readonly int[] _ch3OpFNum = new int[4];
        private readonly int[] _ch3OpBlock = new int[4];
        private readonly int[] _ch3OpFNumLatch = new int[4];
        private readonly int[] _ch3OpBlockLatch = new int[4];
        private bool _ch3SpecialMode = false;

        private int _addrLatch0 = 0;
        private int _addrLatch1 = 0;

        // DAC (Channel 6 replacement when enabled)
        private bool _dacEnabled = false;
        private byte _dacData = 0x80;

        // Hardware LFO (7-bit counter 0..127 stepped at native / divider)
        private bool _lfoEnabled = false;
        private int _lfoFreqIdx = 0;
        private int _lfoTimer = 0;
        private int _lfoCounter = 0; // 0..127

        // Hardware Envelope Generator divider (clocks EG every 3 native FM samples)
        private int _egClock = 0;
        private uint _egCounter = 0;

        // Native clock -> 44100 Hz resampler state
        private double _nativeAcc = 0.0;
        private double _prevOutL = 0.0;
        private double _prevOutR = 0.0;
        private double _currOutL = 0.0;
        private double _currOutR = 0.0;

        // YM2612 Timers A & B
        private int _timerAVal = 0;   // 10-bit
        private int _timerBVal = 0;   // 8-bit
        private byte _timerCtrl = 0;
        private double _timerACounter = 0.0;
        private double _timerBCounter = 0.0;
        private byte _status = 0;

        // Oscilloscope ring buffers per channel (44.1kHz stereo)
        public const int ScopeBufferSize = 512;
        private readonly float[][] _scopeL = new float[6][];
        private readonly float[][] _scopeR = new float[6][];
        private int _scopeWritePos = 0;

        // Channel Mute / Solo & live metrics
        private readonly bool[] _muted = new bool[6];
        private readonly bool[] _solo = new bool[6];
        private readonly double[] _peakL = new double[6];
        private readonly double[] _peakR = new double[6];
        private readonly double[] _chCurL = new double[6];
        private readonly double[] _chCurR = new double[6];
        private readonly byte[] _visTrigger = new byte[6];

        // Read-only telemetry for external music visualizers
        public bool IsDacEnabled { get { return _dacEnabled; } }
        public byte DacData { get { return _dacData; } }
        public bool IsLfoEnabled { get { return _lfoEnabled; } }
        public int LfoFreqIdx { get { return _lfoFreqIdx; } }
        public bool IsCh3SpecialMode { get { return _ch3SpecialMode; } }

        // Hardware ROM Lookup Tables
        private static readonly double[] SineTable = new double[1024];
        private static readonly double[] EnvLinearTable = new double[1024]; // 0..1023 (0..96 dB)
        private static readonly double[] FbScaleTable = new double[8];
        private readonly double[] _tmpOpOut = new double[4];
        private readonly uint[] _tmpPh = new uint[4];
        private readonly double[] _tmpEnv = new double[4];

        // Hardware LFO period in native 53.267 kHz samples (~3.98 Hz .. 72.2 Hz)
        private static readonly int[] LfoSamplesTable = new int[] { 108, 77, 71, 67, 62, 44, 8, 5 };
        private static readonly int[] AmShiftTable = new int[] { 8, 3, 1, 0 }; // 0, 1.4, 5.9, 11.8 dB
        // Hardware LFO PM depth steps (8 FMS levels x 8 quarter-wave indices)
        private static readonly int[,] LfoPmTable = new int[8, 8]
        {
            { 0, 0, 0, 0, 0, 0, 0, 0 },
            { 0, 0, 0, 0, 1, 1, 1, 1 },
            { 0, 0, 0, 1, 1, 1, 2, 2 },
            { 0, 0, 1, 1, 2, 2, 3, 3 },
            { 0, 0, 1, 2, 2, 2, 3, 4 },
            { 0, 0, 1, 2, 3, 3, 4, 5 },
            { 0, 0, 2, 3, 4, 4, 5, 6 },
            { 0, 0, 2, 4, 5, 5, 6, 8 }
        };

        // YM2612 Hardware Detune Table (4 magnitudes x 32 keycodes)
        private static readonly int[,] DtTab = new int[4, 32]
        {
            { 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0 },
            { 0,0,0,0, 1,1,1,1, 1,1,1,1, 2,2,2,2, 2,3,3,3, 4,4,4,5, 5,6,6,7, 8,8,8,8 },
            { 1,1,1,1, 2,2,2,2, 2,3,3,3, 4,4,4,5, 5,6,6,7, 8,8,9,10, 11,12,13,14, 16,16,16,16 },
            { 2,2,2,2, 2,3,3,3, 4,4,4,5, 5,6,6,7, 8,8,9,10, 11,12,13,14, 16,17,19,20, 22,22,22,22 }
        };

        // Nuked-OPN2 / YM2612 Hardware Envelope Increment Table (19 rows x 8 cycle steps)
        private static readonly int[,] EgInc = new int[19, 8]
        {
            { 0,1, 0,1, 0,1, 0,1 }, //  0: 4/8
            { 0,1, 0,1, 1,1, 0,1 }, //  1: 5/8
            { 0,1, 1,1, 0,1, 1,1 }, //  2: 6/8
            { 0,1, 1,1, 1,1, 1,1 }, //  3: 7/8
            { 1,1, 0,1, 1,1, 1,1 }, //  4: 7/8 alt
            { 1,1, 1,1, 1,1, 1,1 }, //  5: 8/8 = 1.0
            { 1,1, 1,2, 1,1, 1,2 }, //  6: 10/8 = 1.25
            { 1,2, 1,1, 1,2, 1,2 }, //  7: 11/8
            { 1,2, 1,2, 1,2, 1,2 }, //  8: 12/8 = 1.5
            { 1,2, 2,2, 1,2, 2,2 }, //  9: 14/8 = 1.75
            { 2,2, 1,2, 2,2, 2,2 }, // 10: 15/8
            { 2,2, 2,2, 2,2, 2,2 }, // 11: 16/8 = 2.0
            { 2,4, 2,4, 2,4, 2,4 }, // 12: 24/8 = 3.0
            { 2,4, 4,4, 2,4, 4,4 }, // 13: 28/8 = 3.5
            { 4,4, 2,4, 4,4, 4,4 }, // 14: 30/8
            { 4,4, 4,4, 4,4, 4,4 }, // 15: 32/8 = 4.0
            { 4,8, 4,8, 4,8, 4,8 }, // 16: 48/8 = 6.0
            { 4,8, 8,8, 4,8, 8,8 }, // 17: 56/8 = 7.0
            { 8,8, 4,8, 8,8, 8,8 }  // 18: 60/8 = 7.5
        };

        private static readonly int[] EgRateRow = new int[64];
        private static readonly int[] EgRateShift = new int[64];

        static Ym2612()
        {
            for (int i = 0; i < 1024; i++)
            {
                SineTable[i] = Math.Sin(2.0 * Math.PI * (i + 0.5) / 1024.0);
                double db = (i * 96.0) / 1024.0;
                EnvLinearTable[i] = Math.Pow(10.0, -db / 20.0);
            }
            EnvLinearTable[1023] = 0.0;

            for (int b = 0; b < 8; b++)
            {
                // YM2612 Feedback: (prev1 + prev2) >> (10 - fb), scaled cleanly to normalized phase
                FbScaleTable[b] = (b == 0) ? 0.0 : Math.Pow(2.0, b - 7);
            }

            // Build hardware EG rate shift and EgInc row tables for effRate = 0..63
            for (int r = 0; r < 64; r++)
            {
                if (r < 4)
                {
                    EgRateShift[r] = 11;
                    EgRateRow[r] = -1; // increment = 0
                }
                else if (r < 48)
                {
                    EgRateShift[r] = 11 - (r >> 2);
                    EgRateRow[r] = r & 3;
                }
                else
                {
                    EgRateShift[r] = 0;
                    int sub = r - 48; // 0..15
                    switch (sub)
                    {
                        case 0:  EgRateRow[r] = 5;  break; // 1.0
                        case 1:  EgRateRow[r] = 6;  break; // 1.25
                        case 2:  EgRateRow[r] = 8;  break; // 1.5
                        case 3:  EgRateRow[r] = 9;  break; // 1.75
                        case 4:  EgRateRow[r] = 11; break; // 2.0
                        case 5:  EgRateRow[r] = 11; break; // 2.0 -> 2.5 approx
                        case 6:  EgRateRow[r] = 12; break; // 3.0
                        case 7:  EgRateRow[r] = 13; break; // 3.5
                        case 8:  EgRateRow[r] = 15; break; // 4.0
                        case 9:  EgRateRow[r] = 15; break; // 4.0 -> 5.0
                        case 10: EgRateRow[r] = 16; break; // 6.0
                        case 11: EgRateRow[r] = 17; break; // 7.0
                        default: EgRateRow[r] = 18; break; // 7.5 (max)
                    }
                }
            }
        }

        public Ym2612()
        {
            for (int c = 0; c < 6; c++)
            {
                _channels[c] = new Channel();
                _scopeL[c] = new float[ScopeBufferSize];
                _scopeR[c] = new float[ScopeBufferSize];
            }
            Reset();
        }

        public void Reset()
        {
            for (int c = 0; c < 6; c++)
            {
                _channels[c].Reset();
                _peakL[c] = 0.0;
                _peakR[c] = 0.0;
                _chCurL[c] = 0.0;
                _chCurR[c] = 0.0;
                _visTrigger[c] = 0;
                Array.Clear(_scopeL[c], 0, ScopeBufferSize);
                Array.Clear(_scopeR[c], 0, ScopeBufferSize);
            }
            for (int i = 0; i < 4; i++)
            {
                _ch3OpFNum[i] = 0;
                _ch3OpBlock[i] = 0;
                _ch3OpFNumLatch[i] = 0;
                _ch3OpBlockLatch[i] = 0;
            }
            _ch3SpecialMode = false;
            _addrLatch0 = 0;
            _addrLatch1 = 0;
            _dacEnabled = false;
            _dacData = 0x80;
            _lfoEnabled = false;
            _lfoFreqIdx = 0;
            _lfoTimer = 0;
            _lfoCounter = 0;
            _egClock = 0;
            _egCounter = 0;
            _nativeAcc = 0.0;
            _prevOutL = 0.0;
            _prevOutR = 0.0;
            _currOutL = 0.0;
            _currOutR = 0.0;
            _timerAVal = 0;
            _timerBVal = 0;
            _timerCtrl = 0;
            _timerACounter = 0.0;
            _timerBCounter = 0.0;
            _status = 0;
            _scopeWritePos = 0;
        }

        public void SetMute(int ch, bool mute) { if (ch >= 0 && ch < 6) _muted[ch] = mute; }
        public void SetSolo(int ch, bool solo) { if (ch >= 0 && ch < 6) _solo[ch] = solo; }
        public bool GetMute(int ch) { return (ch >= 0 && ch < 6) ? _muted[ch] : false; }
        public bool GetSolo(int ch) { return (ch >= 0 && ch < 6) ? _solo[ch] : false; }

        public byte ReadStatus()
        {
            // Bit 7 = busy (0 = ready), Bits 1..0 = Timer B/A overflow flags
            return (byte)(_status & 0x03);
        }

        public void WritePort(int port, byte data)
        {
            switch (port & 3)
            {
                case 0:
                    _addrLatch0 = data;
                    break;
                case 1:
                    WriteRegister(0, _addrLatch0, data);
                    break;
                case 2:
                    _addrLatch1 = data;
                    break;
                case 3:
                    WriteRegister(1, _addrLatch1, data);
                    break;
            }
        }

        private void WriteRegister(int part, int reg, byte val)
        {
            if (part == 0 && reg < 0x30)
            {
                switch (reg)
                {
                    case 0x22:
                        _lfoEnabled = (val & 0x08) != 0;
                        _lfoFreqIdx = val & 0x07;
                        if (!_lfoEnabled) _lfoCounter = 0;
                        break;
                    case 0x24:
                        _timerAVal = (_timerAVal & 0x03) | (val << 2);
                        break;
                    case 0x25:
                        _timerAVal = (_timerAVal & 0x3FC) | (val & 0x03);
                        break;
                    case 0x26:
                        _timerBVal = val;
                        break;
                    case 0x27:
                        _ch3SpecialMode = (val & 0xC0) != 0;
                        if ((val & 0x01) != 0 && (_timerCtrl & 0x01) == 0) _timerACounter = 0.0;
                        if ((val & 0x02) != 0 && (_timerCtrl & 0x02) == 0) _timerBCounter = 0.0;
                        _timerCtrl = (byte)(val & 0x3F);
                        if ((val & 0x10) != 0) _status &= unchecked((byte)~0x01);
                        if ((val & 0x20) != 0) _status &= unchecked((byte)~0x02);
                        break;
                    case 0x28:
                        HandleKeyOnOff(val);
                        break;
                    case 0x2A:
                        if (_dacEnabled && Math.Abs(val - 128) > 20 && _peakL[5] < 0.08 && _peakR[5] < 0.08)
                        {
                            _visTrigger[5] = 1;
                        }
                        _dacData = val;
                        break;
                    case 0x2B:
                        _dacEnabled = (val & 0x80) != 0;
                        break;
                }
                return;
            }

            if (reg >= 0x30 && reg <= 0x9F)
            {
                int chOffset = reg & 0x03;
                if (chOffset == 3) return;
                int chIdx = part * 3 + chOffset;
                // Hardware slot mapping: bits 3..2 -> 0=Op1, 1=Op3, 2=Op2, 3=Op4
                int rawSlot = (reg >> 2) & 0x03;
                int opIdx = (rawSlot == 0) ? 0 : (rawSlot == 1) ? 2 : (rawSlot == 2) ? 1 : 3;
                Operator op = _channels[chIdx].Ops[opIdx];

                switch (reg & 0xF0)
                {
                    case 0x30:
                        op.Dt = (val >> 4) & 0x07;
                        op.Mul = val & 0x0F;
                        break;
                    case 0x40:
                        op.Tl = val & 0x7F;
                        break;
                    case 0x50:
                        op.Rs = (val >> 6) & 0x03;
                        op.Ar = val & 0x1F;
                        break;
                    case 0x60:
                        op.Am = (val >> 7) & 0x01;
                        op.D1r = val & 0x1F;
                        break;
                    case 0x70:
                        op.D2r = val & 0x1F;
                        break;
                    case 0x80:
                        op.D1l = (val >> 4) & 0x0F;
                        op.Rr = val & 0x0F;
                        break;
                    case 0x90:
                        op.SsgEg = val & 0x0F;
                        break;
                }
                return;
            }

            if (reg >= 0xA0 && reg <= 0xB6)
            {
                int chOffset = reg & 0x03;
                if (chOffset == 3) return;
                int chIdx = part * 3 + chOffset;
                Channel ch = _channels[chIdx];

                if (reg >= 0xA0 && reg <= 0xA2)
                {
                    ch.FNum = (ch.FNumLatch & 0x700) | val;
                    ch.Block = ch.BlockLatch;
                }
                else if (reg >= 0xA4 && reg <= 0xA6)
                {
                    ch.BlockLatch = (val >> 3) & 0x07;
                    ch.FNumLatch = (val & 0x07) << 8;
                }
                else if (part == 0 && reg >= 0xA8 && reg <= 0xAA)
                {
                    int slotMap = (reg - 0xA8);
                    int opIdx = (slotMap == 0) ? 2 : (slotMap == 1) ? 0 : 1;
                    _ch3OpFNum[opIdx] = (_ch3OpFNumLatch[opIdx] & 0x700) | val;
                    _ch3OpBlock[opIdx] = _ch3OpBlockLatch[opIdx];
                }
                else if (part == 0 && reg >= 0xAC && reg <= 0xAE)
                {
                    int slotMap = (reg - 0xAC);
                    int opIdx = (slotMap == 0) ? 2 : (slotMap == 1) ? 0 : 1;
                    _ch3OpBlockLatch[opIdx] = (val >> 3) & 0x07;
                    _ch3OpFNumLatch[opIdx] = (val & 0x07) << 8;
                }
                else if (reg >= 0xB0 && reg <= 0xB2)
                {
                    ch.Feedback = (val >> 3) & 0x07;
                    ch.Algorithm = val & 0x07;
                }
                else if (reg >= 0xB4 && reg <= 0xB6)
                {
                    ch.PanL = (val & 0x80) != 0;
                    ch.PanR = (val & 0x40) != 0;
                    ch.Ams = (val >> 4) & 0x03;
                    ch.Fms = val & 0x07;
                }
            }
        }

        private static int ComputeKeyCode(int fnum, int block)
        {
            int f11 = (fnum >> 10) & 1;
            int f10 = (fnum >> 9) & 1;
            int f9 = (fnum >> 8) & 1;
            int f8 = (fnum >> 7) & 1;
            int bit0 = (f11 & (f10 | f9 | f8)) | ((f11 ^ 1) & f10 & f9 & f8);
            return ((block & 7) << 2) | (f11 << 1) | bit0;
        }

        private void HandleKeyOnOff(byte val)
        {
            int rawCh = val & 0x07;
            if ((rawCh & 0x03) == 3) return;
            int chIdx = (rawCh >= 4) ? (3 + (rawCh & 0x03)) : rawCh;
            Channel ch = _channels[chIdx];

            for (int opIdx = 0; opIdx < 4; opIdx++)
            {
                bool on = ((val >> (4 + opIdx)) & 1) != 0;
                Operator op = ch.Ops[opIdx];
                if (on && !op.KeyIsOn)
                {
                    op.KeyIsOn = true;
                    op.PhaseAcc = 0;
                    op.SsgInv = false;
                    _visTrigger[chIdx] = 1;

                    int fnum = (chIdx == 2 && _ch3SpecialMode && opIdx < 3) ? _ch3OpFNum[opIdx] : ch.FNum;
                    int block = (chIdx == 2 && _ch3SpecialMode && opIdx < 3) ? _ch3OpBlock[opIdx] : ch.Block;
                    int kc = ComputeKeyCode(fnum, block);
                    int rks = kc >> (3 - op.Rs);
                    int effAr = (op.Ar == 0) ? 0 : Math.Min(63, (op.Ar << 1) + rks);

                    if (effAr >= 62)
                    {
                        op.EnvAtten = 0;
                        op.State = EgState.Decay;
                    }
                    else
                    {
                        op.State = EgState.Attack;
                    }
                }
                else if (!on && op.KeyIsOn)
                {
                    op.KeyIsOn = false;
                    if (op.State != EgState.Off)
                    {
                        if ((op.SsgEg & 8) != 0 && op.SsgInv != ((op.SsgEg & 4) != 0))
                        {
                            op.EnvAtten = (512 - op.EnvAtten) & 0x3FF;
                        }
                        op.SsgInv = false;
                        op.State = EgState.Release;
                    }
                }
            }
        }

        public void AdvanceTimers(double cpuCycles)
        {
            double nativeTicks = cpuCycles / 144.0;
            if ((_timerCtrl & 0x01) != 0)
            {
                _timerACounter += nativeTicks;
                double periodA = 1024 - _timerAVal;
                if (periodA < 1) periodA = 1;
                if (_timerACounter >= periodA)
                {
                    _timerACounter -= periodA;
                    if ((_timerCtrl & 0x04) != 0) _status |= 0x01;
                }
            }
            if ((_timerCtrl & 0x02) != 0)
            {
                _timerBCounter += nativeTicks;
                double periodB = (256 - _timerBVal) * 16.0;
                if (periodB < 16) periodB = 16;
                if (_timerBCounter >= periodB)
                {
                    _timerBCounter -= periodB;
                    if ((_timerCtrl & 0x08) != 0) _status |= 0x02;
                }
            }
        }

        public void StepSample(out double outLeft, out double outRight)
        {
            double nativeRate = (IsPal ? MasterClockPal : MasterClockNtsc) / 144.0;
            _nativeAcc += nativeRate / OutputRate;

            while (_nativeAcc >= 1.0)
            {
                _nativeAcc -= 1.0;
                _prevOutL = _currOutL;
                _prevOutR = _currOutR;
                StepNativeClock(out _currOutL, out _currOutR);
            }

            double frac = _nativeAcc;
            double sampleL = _prevOutL + (_currOutL - _prevOutL) * frac;
            double sampleR = _prevOutR + (_currOutR - _prevOutR) * frac;

            // Update per-channel oscilloscope & peak meters at 44.1kHz
            for (int c = 0; c < 6; c++)
            {
                double chL = _chCurL[c];
                double chR = _chCurR[c];
                _scopeL[c][_scopeWritePos] = (float)chL;
                _scopeR[c][_scopeWritePos] = (float)chR;

                double absL = Math.Abs(chL);
                double absR = Math.Abs(chR);
                _peakL[c] = (absL > _peakL[c]) ? absL : (_peakL[c] * 0.998);
                _peakR[c] = (absR > _peakR[c]) ? absR : (_peakR[c] * 0.998);
            }
            _scopeWritePos = (_scopeWritePos + 1) & (ScopeBufferSize - 1);

            outLeft = sampleL * 0.28;
            outRight = sampleR * 0.28;
        }

        private void StepNativeClock(out double outL, out double outR)
        {
            // Step LFO
            if (_lfoEnabled)
            {
                _lfoTimer++;
                if (_lfoTimer >= LfoSamplesTable[_lfoFreqIdx & 7])
                {
                    _lfoTimer = 0;
                    _lfoCounter = (_lfoCounter + 1) & 0x7F;
                }
            }

            // Step Hardware EG divider (clocks EG every 3 native FM samples)
            bool tickEg = false;
            _egClock++;
            if (_egClock >= 3)
            {
                _egClock = 0;
                _egCounter++;
                tickEg = true;
            }

            bool anySolo = false;
            for (int c = 0; c < 6; c++) { if (_solo[c]) { anySolo = true; break; } }

            double sumL = 0.0;
            double sumR = 0.0;

            for (int c = 0; c < 6; c++)
            {
                Channel ch = _channels[c];
                double chOut;

                if (c == 5 && _dacEnabled)
                {
                    chOut = ((_dacData - 128) / 128.0) * 0.75;
                    // Still clock FM ch6 envelopes silently so mode switch stays clean
                    if (tickEg)
                    {
                        for (int i = 0; i < 4; i++)
                        {
                            Operator op = ch.Ops[i];
                            if (op.State != EgState.Off)
                                UpdateEnvelopeHardware(op, ComputeKeyCode(ch.FNum, ch.Block));
                        }
                    }
                }
                else
                {
                    chOut = ComputeFmChannelNative(c, ch, tickEg);
                    // 9-bit YM2612 hardware DAC ladder quantization (per channel)
                    chOut = Math.Truncate(chOut * 256.0) / 256.0;
                }

                double chL = ch.PanL ? chOut : 0.0;
                double chR = ch.PanR ? chOut : 0.0;
                _chCurL[c] = chL;
                _chCurR[c] = chR;

                bool audible = !_muted[c] && (!anySolo || _solo[c]);
                if (audible)
                {
                    sumL += chL;
                    sumR += chR;
                }
            }

            outL = sumL;
            outR = sumR;
        }

        private double ComputeFmChannelNative(int chIdx, Channel ch, bool tickEg)
        {
            double[] opOut = _tmpOpOut;
            uint[] ph = _tmpPh;
            double[] env = _tmpEnv;
            bool anyActive = false;

            int lfoStep = _lfoCounter >> 2; // 0..31
            int amBase = _lfoEnabled ? ((_lfoCounter < 64) ? (_lfoCounter << 1) : ((127 - _lfoCounter) << 1)) : 0;

            for (int i = 0; i < 4; i++)
            {
                Operator op = ch.Ops[i];
                if (op.State == EgState.Off && op.EnvAtten >= 1020)
                {
                    env[i] = 0.0;
                    continue;
                }
                anyActive = true;

                int fnum = (chIdx == 2 && _ch3SpecialMode && i < 3) ? _ch3OpFNum[i] : ch.FNum;
                int block = (chIdx == 2 && _ch3SpecialMode && i < 3) ? _ch3OpBlock[i] : ch.Block;
                int kc = ComputeKeyCode(fnum, block);

                // Phase generator with hardware PM & Detune
                int effFnum = fnum << 1;
                if (_lfoEnabled && ch.Fms > 0)
                {
                    int pmStep = lfoStep & 0x07;
                    if ((lfoStep & 0x08) != 0) pmStep = 7 - pmStep;
                    int pmShift = LfoPmTable[ch.Fms & 7, pmStep];
                    int pmDelta = ((fnum >> 7) * pmShift) >> 2;
                    if ((lfoStep & 0x10) != 0) effFnum -= pmDelta;
                    else effFnum += pmDelta;
                    effFnum &= 0xFFF;
                }

                int baseFreq = (effFnum << (block & 7)) >> 2;
                int dtMag = op.Dt & 3;
                int dtDelta = DtTab[dtMag, kc];
                if ((op.Dt & 4) != 0) baseFreq -= dtDelta;
                else baseFreq += dtDelta;
                baseFreq &= 0x1FFFF;

                int freqInc = (op.Mul == 0) ? (baseFreq >> 1) : (baseFreq * op.Mul);
                op.PhaseAcc = (op.PhaseAcc + (uint)freqInc) & 0xFFFFFu;
                ph[i] = op.PhaseAcc >> 10; // 10-bit 0..1023

                if (tickEg)
                {
                    UpdateEnvelopeHardware(op, kc);
                }

                int egOut = op.EnvAtten;
                if ((op.SsgEg & 8) != 0 && op.SsgInv != ((op.SsgEg & 4) != 0) &&
                    op.State != EgState.Release && op.State != EgState.Off)
                {
                    egOut = (512 - egOut) & 0x3FF;
                }

                int amAtten = (_lfoEnabled && op.Am != 0 && ch.Ams > 0) ? (amBase >> AmShiftTable[ch.Ams & 3]) : 0;
                int totalAtten = egOut + (op.Tl << 3) + amAtten;

                if (totalAtten >= 1023)
                {
                    env[i] = 0.0;
                }
                else
                {
                    if (totalAtten < 0) totalAtten = 0;
                    env[i] = EnvLinearTable[totalAtten];
                }
            }

            if (!anyActive) return 0.0;

            // Operator 1 with hardware 2-sample feedback
            double fbMod = 0.0;
            if (ch.Feedback > 0)
            {
                fbMod = 0.5 * (ch.FbPrev1 + ch.FbPrev2) * FbScaleTable[ch.Feedback & 7];
            }
            opOut[0] = EvalSinPhase((ph[0] / 1024.0) + fbMod) * env[0];
            ch.FbPrev2 = ch.FbPrev1;
            ch.FbPrev1 = opOut[0];

            const double ModIndex = 2.0; // YM2612 modulator index (mod >> 1 into 10-bit phase)

            switch (ch.Algorithm)
            {
                case 0: // 1 -> 2 -> 3 -> 4
                    opOut[1] = EvalSinPhase((ph[1] / 1024.0) + opOut[0] * ModIndex) * env[1];
                    opOut[2] = EvalSinPhase((ph[2] / 1024.0) + opOut[1] * ModIndex) * env[2];
                    opOut[3] = EvalSinPhase((ph[3] / 1024.0) + opOut[2] * ModIndex) * env[3];
                    return opOut[3];

                case 1: // (1 + 2) -> 3 -> 4
                    opOut[1] = SineTable[ph[1] & 1023] * env[1];
                    opOut[2] = EvalSinPhase((ph[2] / 1024.0) + (opOut[0] + opOut[1]) * ModIndex) * env[2];
                    opOut[3] = EvalSinPhase((ph[3] / 1024.0) + opOut[2] * ModIndex) * env[3];
                    return opOut[3];

                case 2: // (1 + (2 -> 3)) -> 4
                    opOut[1] = SineTable[ph[1] & 1023] * env[1];
                    opOut[2] = EvalSinPhase((ph[2] / 1024.0) + opOut[1] * ModIndex) * env[2];
                    opOut[3] = EvalSinPhase((ph[3] / 1024.0) + (opOut[0] + opOut[2]) * ModIndex) * env[3];
                    return opOut[3];

                case 3: // ((1 -> 2) + 3) -> 4
                    opOut[1] = EvalSinPhase((ph[1] / 1024.0) + opOut[0] * ModIndex) * env[1];
                    opOut[2] = SineTable[ph[2] & 1023] * env[2];
                    opOut[3] = EvalSinPhase((ph[3] / 1024.0) + (opOut[1] + opOut[2]) * ModIndex) * env[3];
                    return opOut[3];

                case 4: // (1 -> 2) + (3 -> 4)
                    opOut[1] = EvalSinPhase((ph[1] / 1024.0) + opOut[0] * ModIndex) * env[1];
                    opOut[2] = SineTable[ph[2] & 1023] * env[2];
                    opOut[3] = EvalSinPhase((ph[3] / 1024.0) + opOut[2] * ModIndex) * env[3];
                    return opOut[1] + opOut[3];

                case 5: // 1 -> (2 + 3 + 4)
                    opOut[1] = EvalSinPhase((ph[1] / 1024.0) + opOut[0] * ModIndex) * env[1];
                    opOut[2] = EvalSinPhase((ph[2] / 1024.0) + opOut[0] * ModIndex) * env[2];
                    opOut[3] = EvalSinPhase((ph[3] / 1024.0) + opOut[0] * ModIndex) * env[3];
                    return opOut[1] + opOut[2] + opOut[3];

                case 6: // (1 -> 2) + 3 + 4
                    opOut[1] = EvalSinPhase((ph[1] / 1024.0) + opOut[0] * ModIndex) * env[1];
                    opOut[2] = SineTable[ph[2] & 1023] * env[2];
                    opOut[3] = SineTable[ph[3] & 1023] * env[3];
                    return opOut[1] + opOut[2] + opOut[3];

                default: // 7: 1 + 2 + 3 + 4
                    opOut[1] = SineTable[ph[1] & 1023] * env[1];
                    opOut[2] = SineTable[ph[2] & 1023] * env[2];
                    opOut[3] = SineTable[ph[3] & 1023] * env[3];
                    return opOut[0] + opOut[1] + opOut[2] + opOut[3];
            }
        }

        private static double EvalSinPhase(double normalizedPhase)
        {
            double p = normalizedPhase - Math.Floor(normalizedPhase);
            int idx = (int)(p * 1024.0) & 1023;
            return SineTable[idx];
        }

        private int GetEgIncrement(int effRate)
        {
            if (effRate < 4) return 0;
            int shift = EgRateShift[effRate];
            if ((_egCounter & ((1u << shift) - 1u)) != 0u) return 0;
            int row = EgRateRow[effRate];
            if (row < 0) return 0;
            int cycle = (int)((_egCounter >> shift) & 7u);
            return EgInc[row, cycle];
        }

        private void UpdateEnvelopeHardware(Operator op, int keyCode)
        {
            int rks = keyCode >> (3 - op.Rs);
            bool ssgOn = (op.SsgEg & 0x08) != 0;

            // SSG-EG boundary check at -48 dB (atten >= 512)
            if (ssgOn && op.KeyIsOn && op.EnvAtten >= 512 && op.State != EgState.Attack)
            {
                if ((op.SsgEg & 0x01) != 0)
                {
                    // Hold mode
                    if ((op.SsgEg & 0x02) != 0) op.SsgInv = true;
                    op.EnvAtten = 512;
                }
                else
                {
                    // Loop mode
                    if ((op.SsgEg & 0x02) != 0) op.SsgInv = !op.SsgInv;
                    op.EnvAtten = 0;
                    int effAr = (op.Ar == 0) ? 0 : Math.Min(63, (op.Ar << 1) + rks);
                    op.State = (effAr >= 62) ? EgState.Decay : EgState.Attack;
                }
            }

            switch (op.State)
            {
                case EgState.Attack:
                    if (op.Ar == 0) break;
                    int effAr = Math.Min(63, (op.Ar << 1) + rks);
                    if (effAr >= 62)
                    {
                        op.EnvAtten = 0;
                        op.State = EgState.Decay;
                        break;
                    }
                    int aInc = GetEgIncrement(effAr);
                    if (aInc > 0)
                    {
                        op.EnvAtten += ((~op.EnvAtten) * aInc) >> 4;
                        if (op.EnvAtten <= 0)
                        {
                            op.EnvAtten = 0;
                            op.State = EgState.Decay;
                        }
                    }
                    break;

                case EgState.Decay:
                    int sl = (op.D1l == 15) ? 992 : (op.D1l << 5);
                    if (op.D1r > 0)
                    {
                        int effDr = Math.Min(63, (op.D1r << 1) + rks);
                        int dInc = GetEgIncrement(effDr);
                        if (ssgOn) dInc <<= 2;
                        op.EnvAtten += dInc;
                    }
                    if (op.EnvAtten >= sl)
                    {
                        op.EnvAtten = sl;
                        op.State = EgState.Sustain;
                    }
                    break;

                case EgState.Sustain:
                    if (op.D2r > 0)
                    {
                        int effSr = Math.Min(63, (op.D2r << 1) + rks);
                        int sInc = GetEgIncrement(effSr);
                        if (ssgOn) sInc <<= 2;
                        op.EnvAtten += sInc;
                        if (op.EnvAtten >= 1023)
                        {
                            op.EnvAtten = 1023;
                            op.State = EgState.Off;
                        }
                    }
                    break;

                case EgState.Release:
                    int effRr = Math.Min(63, (op.Rr << 2) + 2 + rks);
                    int rInc = GetEgIncrement(effRr);
                    if (ssgOn) rInc <<= 2;
                    op.EnvAtten += rInc;
                    if (op.EnvAtten >= 1023)
                    {
                        op.EnvAtten = 1023;
                        op.State = EgState.Off;
                    }
                    break;
            }
        }

        public void CopyScopeBuffer(int channel, float[] destL, float[] destR)
        {
            if (channel < 0 || channel >= 6) return;
            int pos = _scopeWritePos;
            if (destL != null)
            {
                int len = Math.Min(destL.Length, ScopeBufferSize);
                float[] sL = _scopeL[channel];
                for (int i = 0; i < len; i++)
                    destL[i] = sL[(pos - len + i + ScopeBufferSize) & (ScopeBufferSize - 1)];
            }
            if (destR != null)
            {
                int len = Math.Min(destR.Length, ScopeBufferSize);
                float[] sR = _scopeR[channel];
                for (int i = 0; i < len; i++)
                    destR[i] = sR[(pos - len + i + ScopeBufferSize) & (ScopeBufferSize - 1)];
            }
        }

        public YmChannelStatus GetChannelStatus(int chIdx)
        {
            Channel ch = _channels[chIdx];
            YmChannelStatus st = new YmChannelStatus();
            st.ChannelIndex = chIdx;
            st.Name = (chIdx == 5 && _dacEnabled) ? "FM 6 (DAC)" : string.Format("FM Ch {0}", chIdx + 1);
            st.IsDac = (chIdx == 5 && _dacEnabled);
            st.PanL = ch.PanL;
            st.PanR = ch.PanR;
            st.Algorithm = ch.Algorithm;
            st.Feedback = ch.Feedback;
            st.FNum = ch.FNum;
            st.Block = ch.Block;
            st.PeakL = Math.Min(1.0, _peakL[chIdx]);
            st.PeakR = Math.Min(1.0, _peakR[chIdx]);
            st.Muted = _muted[chIdx];
            st.Solo = _solo[chIdx];

            bool keyOn = false;
            for (int i = 0; i < 4; i++)
            {
                if (ch.Ops[i].KeyIsOn)
                {
                    keyOn = true;
                    break;
                }
            }
            st.KeyOn = st.IsDac ? (st.PeakL > 0.01 || st.PeakR > 0.01) : keyOn;

            if (st.IsDac)
            {
                st.FrequencyHz = 0.0;
                st.NoteName = "PCM";
            }
            else if (ch.FNum > 0)
            {
                double nativeRate = (IsPal ? MasterClockPal : MasterClockNtsc) / 144.0;
                st.FrequencyHz = (ch.FNum * nativeRate * Math.Pow(2.0, ch.Block - 1)) / 1048576.0;
                st.NoteName = Sn76489.FreqToNote(st.FrequencyHz);
            }
            else
            {
                st.FrequencyHz = 0.0;
                st.NoteName = "---";
            }
            return st;
        }

        public void ClearVisTriggers()
        {
            for (int c = 0; c < 6; c++) _visTrigger[c] = 0;
        }

        public void GetVisChannelData(
            int chIdx,
            out float freqHz,
            out ushort period,
            out byte volL,
            out byte volR,
            out byte pan,
            out byte active,
            out byte trigger,
            out byte algorithm,
            out byte feedback,
            out byte chFlags)
        {
            Channel ch = _channels[chIdx];
            bool isDac = (chIdx == 5 && _dacEnabled);
            double pL = _peakL[chIdx];
            double pR = _peakR[chIdx];
            if (pL < 0.0) pL = 0.0; else if (pL > 1.0) pL = 1.0;
            if (pR < 0.0) pR = 0.0; else if (pR > 1.0) pR = 1.0;

            volL = (byte)(pL * 255.0 + 0.5);
            volR = (byte)(pR * 255.0 + 0.5);
            pan = (byte)((ch.PanL ? 1 : 0) | (ch.PanR ? 2 : 0));
            algorithm = (byte)(ch.Algorithm & 7);
            feedback = (byte)(ch.Feedback & 7);
            period = (ushort)(((ch.Block & 7) << 11) | (ch.FNum & 0x7FF));

            bool keyOn = false;
            for (int i = 0; i < 4; i++)
            {
                if (ch.Ops[i].KeyIsOn) { keyOn = true; break; }
            }

            if (isDac)
            {
                freqHz = 0.0f;
                active = (byte)((pL > 0.01 || pR > 0.01) ? 1 : 0);
            }
            else if (ch.FNum > 0)
            {
                double nativeRate = (IsPal ? MasterClockPal : MasterClockNtsc) / 144.0;
                freqHz = (float)((ch.FNum * nativeRate * Math.Pow(2.0, ch.Block - 1)) / 1048576.0);
                active = (byte)((keyOn || pL > 0.008 || pR > 0.008) ? 1 : 0);
            }
            else
            {
                freqHz = 0.0f;
                active = 0;
            }

            byte rawTrig = _visTrigger[chIdx];
            _visTrigger[chIdx] = 0;
            trigger = (byte)((rawTrig != 0 && active != 0 && (volL > 2 || volR > 2) && !_muted[chIdx]) ? 1 : 0);

            int flags = 0;
            if (isDac) flags |= 1;
            if (keyOn) flags |= 2;
            if (_muted[chIdx]) flags |= 4;
            if (_solo[chIdx]) flags |= 8;
            chFlags = (byte)flags;
        }
    }
}
