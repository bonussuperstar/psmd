using System;
using System.Collections.Generic;

namespace Psmd.Core
{
    public class SvpSnapshot
    {
        public bool Active;
        public uint Pc;
        public uint LastPcWord;
        public ushort LastOp;
        public uint EmuStatus;
        public uint[] Gr;
        public byte[] Ptr;
        public ushort[] Stack;
        public uint[] PmacRead;
        public uint[] PmacWrite;
        public ushort Sync30FE02;
        public ushort Sync30FE06;
        public ushort Sync30FE08;
        public int CyclesLastFrame;
        public int UnhandledOpCount;
        public ushort LastUnhandledOp;
        public int UnhandledPmModeCount;
        public ushort LastUnhandledPmMode;
        public int UnhandledModCount;
        public int UnhandledCondCount;
    }
    /*
     * Sega Virtua Processor (SVP / Samsung SSP1601 DSP) implementation.
     * Based on the documented SSP1601 & SVP memory controller behavior by
     * Gražvydas "notaz" Ignotas and Eke-Eke (Genesis Plus GX).
     */
    public class Svp
    {
        public bool Active = false;

        // 128 KB DRAM (65536 words) and 128 KB Program space (2 KB IRAM + ROM words 0x400..0xFFFF)
        public readonly ushort[] Dram = new ushort[65536];
        public readonly ushort[] IramRom = new ushort[65536];

        // Internal RAM banks: RAM0 [0..255], RAM1 [256..511]
        private readonly ushort[] _ram = new ushort[512];
        // Pointer registers r0..r3 (RAM0), r4..r7 (RAM1)
        private readonly byte[] _ptr = new byte[8];
        // General registers (high 16 bits in >>16, low 16 bits in &0xFFFF)
        private readonly uint[] _gr = new uint[16];
        // 6-level hardware stack
        private readonly ushort[] _stack = new ushort[6];
        // PMAC read/write state [0=read, 1=write][0..5]
        private readonly uint[,] _pmac = new uint[2, 6];

        private byte[] _rom = new byte[0];
        private uint _pc = 0x400;
        private uint _emuStatus = 0;

        private const int SSP_GR0 = 0;
        private const int SSP_X = 1;
        private const int SSP_Y = 2;
        private const int SSP_A = 3;
        private const int SSP_ST = 4;
        private const int SSP_STACK = 5;
        private const int SSP_PC = 6;
        private const int SSP_P = 7;
        private const int SSP_PM0 = 8;
        private const int SSP_PM1 = 9;
        private const int SSP_PM2 = 10;
        private const int SSP_XST = 11;
        private const int SSP_PM4 = 12;
        private const int SSP_GR13 = 13;
        private const int SSP_PMC = 14;
        private const int SSP_AL = 15;

        private const uint SSP_FLAG_L = 1u << 12;
        private const uint SSP_FLAG_Z = 1u << 13;
        private const uint SSP_FLAG_V = 1u << 14;
        private const uint SSP_FLAG_N = 1u << 15;

        private const uint SSP_PMC_HAVE_ADDR = 0x0001u;
        private const uint SSP_PMC_SET = 0x0002u;
        private const uint SSP_WAIT_PM0 = 0x2000u;
        private const uint SSP_WAIT_30FE06 = 0x4000u;
        private const uint SSP_WAIT_30FE08 = 0x8000u;
        private const uint SSP_WAIT_MASK = 0xF000u;

        private ushort _lastOp = 0;
        private uint _lastPcWord = 0;
        private int _cyclesThisFrame = 0;
        public int CyclesLastFrame = 0;
        public int UnhandledOpCount = 0;
        public ushort LastUnhandledOp = 0;
        public int UnhandledPmModeCount = 0;
        public ushort LastUnhandledPmMode = 0;
        public int UnhandledModCount = 0;
        public int UnhandledCondCount = 0;

        public void LoadRom(byte[] romData, bool isSvp)
        {
            _rom = romData ?? new byte[0];
            Active = isSvp;
            Reset();
        }

        public void Reset()
        {
            Array.Clear(Dram, 0, Dram.Length);
            Array.Clear(IramRom, 0, IramRom.Length);
            Array.Clear(_ram, 0, _ram.Length);
            Array.Clear(_ptr, 0, _ptr.Length);
            Array.Clear(_gr, 0, _gr.Length);
            Array.Clear(_stack, 0, _stack.Length);
            Array.Clear(_pmac, 0, _pmac.Length);

            if (Active && _rom.Length >= 0x20000)
            {
                for (int w = 0x400; w < 0x10000; w++)
                {
                    int b = w << 1;
                    IramRom[w] = (ushort)((_rom[b] << 8) | _rom[b + 1]);
                }
            }

            _emuStatus = 0;
            _gr[SSP_GR0] = 0xFFFF0000u;
            _pc = 0x400;
            SetGrH(SSP_PC, 0x400);
            SetGrH(SSP_STACK, 0);
            SetGrH(SSP_ST, 0);
            _lastOp = 0;
            _lastPcWord = 0;
            _cyclesThisFrame = 0;
            CyclesLastFrame = 0;
        }

        public void EndFrame()
        {
            CyclesLastFrame = _cyclesThisFrame;
            _cyclesThisFrame = 0;
        }

        public void ResetDiagnostics()
        {
            UnhandledOpCount = 0;
            LastUnhandledOp = 0;
            UnhandledPmModeCount = 0;
            LastUnhandledPmMode = 0;
            UnhandledModCount = 0;
            UnhandledCondCount = 0;
        }

        public SvpSnapshot GetSnapshot()
        {
            SvpSnapshot s = new SvpSnapshot();
            s.Active = Active;
            s.Pc = _pc & 0xFFFFu;
            s.LastPcWord = _lastPcWord;
            s.LastOp = _lastOp;
            s.EmuStatus = _emuStatus;
            s.Gr = (uint[])_gr.Clone();
            s.Ptr = (byte[])_ptr.Clone();
            s.Stack = (ushort[])_stack.Clone();
            s.PmacRead = new uint[6];
            s.PmacWrite = new uint[6];
            for (int i = 0; i < 6; i++)
            {
                s.PmacRead[i] = _pmac[0, i];
                s.PmacWrite[i] = _pmac[1, i];
            }
            s.Sync30FE02 = Dram[0xFE02 >> 1];
            s.Sync30FE06 = Dram[0xFE06 >> 1];
            s.Sync30FE08 = Dram[0xFE08 >> 1];
            s.CyclesLastFrame = CyclesLastFrame;
            s.UnhandledOpCount = UnhandledOpCount;
            s.LastUnhandledOp = LastUnhandledOp;
            s.UnhandledPmModeCount = UnhandledPmModeCount;
            s.LastUnhandledPmMode = LastUnhandledPmMode;
            s.UnhandledModCount = UnhandledModCount;
            s.UnhandledCondCount = UnhandledCondCount;
            return s;
        }

        public ushort[] GetDramWords(int wordOffset, int count)
        {
            if (count <= 0) return new ushort[0];
            ushort[] res = new ushort[count];
            for (int i = 0; i < count; i++)
            {
                res[i] = Dram[(wordOffset + i) & 0xFFFF];
            }
            return res;
        }

        public ushort[] GetIramWords(int wordOffset, int count)
        {
            if (count <= 0) return new ushort[0];
            ushort[] res = new ushort[count];
            for (int i = 0; i < count; i++)
            {
                res[i] = IramRom[(wordOffset + i) & 0x3FF];
            }
            return res;
        }

        public ushort[] GetInternalRamWords()
        {
            return (ushort[])_ram.Clone();
        }

        public uint[] RenderDramPreview(int mode, int wordOffset, int widthTiles, int heightTiles, ushort[] cram, int palRow, out int outW, out int outH)
        {
            if (widthTiles < 1) widthTiles = 1;
            if (heightTiles < 1) heightTiles = 1;
            outW = widthTiles * 8;
            outH = heightTiles * 8;
            uint[] pixels = new uint[outW * outH];

            uint[] pal = new uint[16];
            bool useGray = (palRow < 0 || cram == null || cram.Length < 64);
            if (!useGray)
            {
                int pBase = (palRow & 3) * 16;
                for (int i = 0; i < 16; i++)
                {
                    ushort c = cram[pBase + i];
                    int r = ((c >> 1) & 7) * 255 / 7;
                    int g = ((c >> 5) & 7) * 255 / 7;
                    int b = ((c >> 9) & 7) * 255 / 7;
                    pal[i] = 0xFF000000u | ((uint)r << 16) | ((uint)g << 8) | (uint)b;
                }
            }
            else
            {
                for (int i = 0; i < 16; i++)
                {
                    int v = i * 17;
                    pal[i] = 0xFF000000u | ((uint)v << 16) | ((uint)v << 8) | (uint)v;
                }
            }

            uint baseByteAddr = (uint)((wordOffset & 0xFFFF) << 1);
            int totalTiles = widthTiles * heightTiles;
            for (int t = 0; t < totalTiles; t++)
            {
                int tx = t % widthTiles;
                int ty = t / widthTiles;
                uint tileByteAddr = baseByteAddr + (uint)(t * 32);

                for (int py = 0; py < 8; py++)
                {
                    uint rowAddr = tileByteAddr + (uint)(py * 4);
                    ushort w0, w1;
                    if (mode == 1)
                    {
                        w0 = ReadCell1_16(rowAddr);
                        w1 = ReadCell1_16(rowAddr + 2u);
                    }
                    else if (mode == 2)
                    {
                        w0 = ReadCell2_16(rowAddr);
                        w1 = ReadCell2_16(rowAddr + 2u);
                    }
                    else
                    {
                        w0 = Dram[(rowAddr >> 1) & 0xFFFF];
                        w1 = Dram[((rowAddr + 2u) >> 1) & 0xFFFF];
                    }

                    int dy = ty * 8 + py;
                    int rowOff = dy * outW + tx * 8;
                    pixels[rowOff + 0] = pal[(w0 >> 12) & 0xF];
                    pixels[rowOff + 1] = pal[(w0 >> 8) & 0xF];
                    pixels[rowOff + 2] = pal[(w0 >> 4) & 0xF];
                    pixels[rowOff + 3] = pal[w0 & 0xF];
                    pixels[rowOff + 4] = pal[(w1 >> 12) & 0xF];
                    pixels[rowOff + 5] = pal[(w1 >> 8) & 0xF];
                    pixels[rowOff + 6] = pal[(w1 >> 4) & 0xF];
                    pixels[rowOff + 7] = pal[w1 & 0xF];
                }
            }
            return pixels;
        }

        private static readonly string[] GrNames = new string[]
        {
            "-", "X", "Y", "A", "ST", "STACK", "PC", "P",
            "PM0", "PM1", "PM2", "XST", "PM4", "GR13", "PMC", "AL"
        };

        private static string CondName(int op)
        {
            switch (op & 0xF0)
            {
                case 0x00: return "";
                case 0x50: return (((op & 0x100) != 0) ? "z " : "nz ");
                case 0x70: return (((op & 0x100) != 0) ? "m " : "p ");
                default: return string.Format("c{0:X2} ", op & 0x1F0);
            }
        }

        private static string AluName(int group)
        {
            switch (group)
            {
                case 0x10: return "sub";
                case 0x30: return "cmp";
                case 0x40: return "add";
                case 0x50: return "and";
                case 0x60: return "or";
                case 0x70: return "eor";
                default: return "alu";
            }
        }

        private static string PtrName(int ri, int isj2, int modi3)
        {
            int t = ri | isj2 | modi3;
            int bank = ((t & 4) != 0) ? 4 : 0;
            int reg3 = t & 3;
            int mod = (t >> 3) & 3;
            if (reg3 == 3)
            {
                return string.Format("({0:X})", bank + mod);
            }
            string s = "r" + (bank + reg3);
            if (mod == 1) return "(" + s + "+!)";
            if (mod == 2) return "(" + s + "-)";
            if (mod == 3) return "(" + s + "+)";
            return "(" + s + ")";
        }

        public static string DisassembleOp(ushort op, ushort nextWord, out int wordsConsumed)
        {
            wordsConsumed = 1;
            int major = op >> 9;
            switch (major)
            {
                case 0x00:
                    if (op == 0) return "nop";
                    return string.Format("ld {0}, {1}", GrNames[(op >> 4) & 0xF], GrNames[op & 0xF]);
                case 0x01:
                    return string.Format("ld {0}, {1}", GrNames[(op >> 4) & 0xF], PtrName(op & 3, (op >> 6) & 4, (op << 1) & 0x18));
                case 0x02:
                    return string.Format("ld {0}, {1}", PtrName(op & 3, (op >> 6) & 4, (op << 1) & 0x18), GrNames[(op >> 4) & 0xF]);
                case 0x03:
                    return string.Format("ld A, ({0:X3})", op & 0x1FF);
                case 0x04:
                    wordsConsumed = 2;
                    return string.Format("ldi {0}, #{1:X4}", GrNames[(op >> 4) & 0xF], nextWord);
                case 0x05:
                    return string.Format("ld {0}, ({1})", GrNames[(op >> 4) & 0xF], PtrName(op & 3, (op >> 6) & 4, (op << 1) & 0x18));
                case 0x06:
                    wordsConsumed = 2;
                    return string.Format("ldi {0}, #{1:X4}", PtrName(op & 3, (op >> 6) & 4, (op << 1) & 0x18), nextWord);
                case 0x07:
                    return string.Format("ld ({0:X3}), A", op & 0x1FF);
                case 0x09:
                    return string.Format("ld {0}, r{1}", GrNames[(op >> 4) & 0xF], (op & 3) | ((op >> 6) & 4));
                case 0x0A:
                    return string.Format("ld r{0}, {1}", (op & 3) | ((op >> 6) & 4), GrNames[(op >> 4) & 0xF]);
                case 0x0C:
                case 0x0D:
                case 0x0E:
                case 0x0F:
                    return string.Format("ldi r{0}, #{1:X2}", (op >> 8) & 7, op & 0xFF);
                case 0x24:
                    wordsConsumed = 2;
                    return string.Format("call {0}{1:X4}", CondName(op), nextWord);
                case 0x25:
                    return string.Format("ld {0}, (A)", GrNames[(op >> 4) & 0xF]);
                case 0x26:
                    wordsConsumed = 2;
                    return string.Format("bra {0}{1:X4}", CondName(op), nextWord);
                case 0x48:
                    {
                        string m;
                        switch (op & 7)
                        {
                            case 2: m = "shr"; break;
                            case 3: m = "shl"; break;
                            case 6: m = "neg"; break;
                            case 7: m = "abs"; break;
                            default: m = "mod" + (op & 7); break;
                        }
                        return string.Format("mod {0}{1}", CondName(op), m);
                    }
                case 0x1B:
                    return string.Format("mpys {0}, {1}", PtrName((op >> 4) & 3, 4, (op >> 3) & 0x18), PtrName(op & 3, 0, (op << 1) & 0x18));
                case 0x4B:
                    return string.Format("mpya {0}, {1}", PtrName((op >> 4) & 3, 4, (op >> 3) & 0x18), PtrName(op & 3, 0, (op << 1) & 0x18));
                case 0x5B:
                    return string.Format("mld {0}, {1}", PtrName((op >> 4) & 3, 4, (op >> 3) & 0x18), PtrName(op & 3, 0, (op << 1) & 0x18));
                case 0x10: case 0x30: case 0x40: case 0x50: case 0x60: case 0x70:
                    return string.Format("{0} A, {1}", AluName(major), GrNames[op & 0xF]);
                case 0x11: case 0x31: case 0x41: case 0x51: case 0x61: case 0x71:
                    return string.Format("{0} A, {1}", AluName(major - 1), PtrName(op & 3, (op >> 6) & 4, (op << 1) & 0x18));
                case 0x13: case 0x33: case 0x43: case 0x53: case 0x63: case 0x73:
                    return string.Format("{0} A, ({1:X3})", AluName(major - 3), op & 0x1FF);
                case 0x14: case 0x34: case 0x44: case 0x54: case 0x64: case 0x74:
                    wordsConsumed = 2;
                    return string.Format("{0} A, #{1:X4}", AluName(major - 4), nextWord);
                case 0x15: case 0x35: case 0x45: case 0x55: case 0x65: case 0x75:
                    return string.Format("{0} A, ({1})", AluName(major - 5), PtrName(op & 3, (op >> 6) & 4, (op << 1) & 0x18));
                case 0x19: case 0x39: case 0x49: case 0x59: case 0x69: case 0x79:
                    return string.Format("{0} A, r{1}", AluName(major - 9), (op & 3) | ((op >> 6) & 4));
                case 0x1C: case 0x3C: case 0x4C: case 0x5C: case 0x6C: case 0x7C:
                    return string.Format("{0} A, #{1:X2}", AluName(major - 12), op & 0xFF);
                default:
                    return string.Format("dw 0x{0:X4}", op);
            }
        }

        public List<string> DisassembleRange(uint startWord, int count)
        {
            List<string> lines = new List<string>(count);
            uint pc = startWord & 0xFFFFu;
            for (int i = 0; i < count; i++)
            {
                ushort op = IramRom[pc];
                ushort next = IramRom[(pc + 1u) & 0xFFFFu];
                int words;
                string mn = DisassembleOp(op, next, out words);
                string mark = (pc == (_pc & 0xFFFFu)) ? "> " : "  ";
                if (words == 2)
                {
                    lines.Add(string.Format("{0}{1:X4}: {2:X4} {3:X4}  {4}", mark, pc, op, next, mn));
                }
                else
                {
                    lines.Add(string.Format("{0}{1:X4}: {2:X4}       {3}", mark, pc, op, mn));
                }
                pc = (pc + (uint)words) & 0xFFFFu;
            }
            return lines;
        }

        private ushort GetGrH(int idx) { return (ushort)(_gr[idx] >> 16); }
        private void SetGrH(int idx, ushort val) { _gr[idx] = (_gr[idx] & 0x0000FFFFu) | ((uint)val << 16); }
        private ushort GetGrL(int idx) { return (ushort)(_gr[idx] & 0xFFFFu); }
        private void SetGrL(int idx, ushort val) { _gr[idx] = (_gr[idx] & 0xFFFF0000u) | val; }

        // =====================================================================
        // 68000 Bus Interface ($300000-$3AFFFF and $A15000-$A1500F)
        // =====================================================================

        public ushort ReadDram16(uint addr)
        {
            return Dram[(addr & 0x1FFFEu) >> 1];
        }

        public byte ReadDram8(uint addr)
        {
            ushort w = ReadDram16(addr);
            return ((addr & 1) != 0) ? (byte)(w & 0xFF) : (byte)(w >> 8);
        }

        public void WriteDram16(uint addr, ushort val)
        {
            uint masked = addr & 0x1FFFEu;
            Dram[masked >> 1] = val;
            if (val != 0)
            {
                uint full = addr & 0x3FFFFEu;
                if (full == 0x30FE06u) _emuStatus &= ~SSP_WAIT_30FE06;
                else if (full == 0x30FE08u) _emuStatus &= ~SSP_WAIT_30FE08;
            }
        }

        public void WriteDram8(uint addr, byte val)
        {
            int idx = (int)((addr & 0x1FFFEu) >> 1);
            ushort cur = Dram[idx];
            ushort next = ((addr & 1) != 0) ? (ushort)((cur & 0xFF00) | val) : (ushort)((cur & 0x00FF) | (val << 8));
            WriteDram16(addr, next);
        }

        public ushort ReadCell1_16(uint addr)
        {
            uint a = (addr & 0xE002u) | ((addr & 0x7Cu) << 6) | ((addr & 0x1F80u) >> 5);
            return Dram[(a & 0x1FFFEu) >> 1];
        }

        public ushort ReadCell2_16(uint addr)
        {
            uint a = (addr & 0xF002u) | ((addr & 0x3Cu) << 6) | ((addr & 0xFC0u) >> 4);
            return Dram[(a & 0x1FFFEu) >> 1];
        }

        public byte ReadCell8(uint addr, bool cell2)
        {
            ushort w = cell2 ? ReadCell2_16(addr) : ReadCell1_16(addr);
            return ((addr & 1) != 0) ? (byte)(w & 0xFF) : (byte)(w >> 8);
        }

        public ushort ReadReg16(uint addr)
        {
            uint off = addr & 0xFEu;
            if ((off & 0xFCu) == 0x00u)
            {
                return GetGrH(SSP_XST);
            }
            if ((off & 0xFEu) == 0x04u)
            {
                ushort data = GetGrH(SSP_PM0);
                SetGrH(SSP_PM0, (ushort)(data & ~1));
                return data;
            }
            return 0xFFFF;
        }

        public byte ReadReg8(uint addr)
        {
            ushort w = ReadReg16(addr);
            return ((addr & 1) != 0) ? (byte)(w & 0xFF) : (byte)(w >> 8);
        }

        public void WriteReg16(uint addr, ushort data)
        {
            uint off = addr & 0xFEu;
            if ((off & 0xFDu) == 0x00u)
            {
                SetGrH(SSP_XST, data);
                SetGrH(SSP_PM0, (ushort)(GetGrH(SSP_PM0) | 2));
                _emuStatus &= ~SSP_WAIT_PM0;
            }
        }

        // =====================================================================
        // SSP1601 Core & Memory Controller
        // =====================================================================

        private void UpdateP()
        {
            int m1 = (short)GetGrH(SSP_X);
            int m2 = (short)GetGrH(SSP_Y);
            _gr[SSP_P] = (uint)(m1 * m2 * 2);
        }

        private void UpdateAccZn()
        {
            uint st = GetGrH(SSP_ST) & ~(SSP_FLAG_Z | SSP_FLAG_N);
            uint a32 = _gr[SSP_A];
            if (a32 == 0) st |= SSP_FLAG_Z;
            else st |= (a32 >> 16) & SSP_FLAG_N;
            SetGrH(SSP_ST, (ushort)st);
        }

        private void UpdateLzvn()
        {
            uint st = GetGrH(SSP_ST) & ~(SSP_FLAG_L | SSP_FLAG_Z | SSP_FLAG_V | SSP_FLAG_N);
            uint a32 = _gr[SSP_A];
            if (a32 == 0) st |= SSP_FLAG_Z;
            else st |= (a32 >> 16) & SSP_FLAG_N;
            SetGrH(SSP_ST, (ushort)st);
        }

        private bool CheckCond(int op)
        {
            uint st = GetGrH(SSP_ST);
            switch (op & 0xF0)
            {
                case 0x00: return true;
                case 0x50: return (((st ^ (uint)(op << 5)) & SSP_FLAG_Z) == 0);
                case 0x70: return (((st ^ (uint)(op << 7)) & SSP_FLAG_N) == 0);
                default: UnhandledCondCount++; return false;
            }
        }

        private ushort ReadStack()
        {
            short sp = (short)(GetGrH(SSP_STACK) - 1);
            if (sp < 0) sp = 5;
            SetGrH(SSP_STACK, (ushort)sp);
            return _stack[sp];
        }

        private void WriteStack(ushort d)
        {
            int sp = GetGrH(SSP_STACK);
            if (sp >= 6) sp = 0;
            _stack[sp++] = d;
            SetGrH(SSP_STACK, (ushort)sp);
        }

        private static int GetInc(int mode)
        {
            int inc = (mode >> 11) & 7;
            if (inc != 0)
            {
                if (inc != 7) inc--;
                inc = 1 << inc;
                if ((mode & 0x8000) != 0) inc = -inc;
            }
            return inc;
        }

        private static ushort OverwriteWrite(ushort dst, ushort d)
        {
            if ((d & 0xF000) != 0) dst = (ushort)((dst & ~0xF000) | (d & 0xF000));
            if ((d & 0x0F00) != 0) dst = (ushort)((dst & ~0x0F00) | (d & 0x0F00));
            if ((d & 0x00F0) != 0) dst = (ushort)((dst & ~0x00F0) | (d & 0x00F0));
            if ((d & 0x000F) != 0) dst = (ushort)((dst & ~0x000F) | (d & 0x000F));
            return dst;
        }

        private uint PmIo(int reg, int write, ushort d)
        {
            if ((_emuStatus & SSP_PMC_SET) != 0)
            {
                if ((_lastOp & 0xFF0F) != 0 && (_lastOp & 0xFFF0) != 0)
                {
                    _emuStatus &= ~SSP_PMC_SET;
                    return 0;
                }
                _pmac[write, reg] = _gr[SSP_PMC];
                _emuStatus &= ~SSP_PMC_SET;
                return 0;
            }

            if ((_emuStatus & SSP_PMC_HAVE_ADDR) != 0)
            {
                _emuStatus &= ~SSP_PMC_HAVE_ADDR;
            }

            if (reg == 4 || (GetGrH(SSP_ST) & 0x60) != 0)
            {
                if (write != 0)
                {
                    uint pm = _pmac[1, reg];
                    int addr = (int)(pm & 0xFFFFu);
                    int mode = (int)(pm >> 16);

                    if ((mode & 0x43FF) == 0x0018) // DRAM
                    {
                        int inc = GetInc(mode);
                        Dram[addr] = ((mode & 0x0400) != 0) ? OverwriteWrite(Dram[addr], d) : d;
                        _pmac[1, reg] = (uint)((int)pm + inc);
                    }
                    else if ((mode & 0xFBFF) == 0x4018) // DRAM cell inc
                    {
                        Dram[addr] = ((mode & 0x0400) != 0) ? OverwriteWrite(Dram[addr], d) : d;
                        _pmac[1, reg] = (uint)((int)pm + (((addr & 1) != 0) ? 31 : 1));
                    }
                    else if ((mode & 0x47FF) == 0x001C) // IRAM
                    {
                        int inc = GetInc(mode);
                        IramRom[addr & 0x3FF] = d;
                        _pmac[1, reg] = (uint)((int)pm + inc);
                    }
                    else
                    {
                        UnhandledPmModeCount++;
                        LastUnhandledPmMode = (ushort)mode;
                    }
                }
                else
                {
                    uint pm = _pmac[0, reg];
                    int addr = (int)(pm & 0xFFFFu);
                    int mode = (int)(pm >> 16);

                    if ((mode & 0xFFF0) == 0x0800) // ROM read, inc 1
                    {
                        _pmac[0, reg] = pm + 1u;
                        int wordIdx = addr | ((mode & 0x0F) << 16);
                        int byteOff = wordIdx << 1;
                        if (byteOff + 1 < _rom.Length)
                            d = (ushort)((_rom[byteOff] << 8) | _rom[byteOff + 1]);
                        else
                            d = 0;
                    }
                    else if ((mode & 0x47FF) == 0x0018) // DRAM read
                    {
                        int inc = GetInc(mode);
                        d = Dram[addr];
                        _pmac[0, reg] = (uint)((int)pm + inc);
                    }
                    else
                    {
                        UnhandledPmModeCount++;
                        LastUnhandledPmMode = (ushort)mode;
                        d = 0;
                    }
                }

                _gr[SSP_PMC] = _pmac[write, reg];
                return d;
            }

            return 0xFFFFFFFFu;
        }

        private ushort ReadPm0()
        {
            uint d = PmIo(0, 0, 0);
            if (d != 0xFFFFFFFFu) return (ushort)d;

            ushort raw = GetGrH(SSP_PM0);
            if ((raw & 2) == 0 && (_lastPcWord == 0x0400 || _lastPcWord == 0xC28F))
            {
                _emuStatus |= SSP_WAIT_PM0;
            }
            SetGrH(SSP_PM0, (ushort)(raw & ~2));
            return raw;
        }

        private void WritePm0(ushort d)
        {
            if (PmIo(0, 1, d) != 0xFFFFFFFFu) return;
            SetGrH(SSP_PM0, d);
        }

        private ushort ReadPm1()
        {
            uint d = PmIo(1, 0, 0);
            return (d != 0xFFFFFFFFu) ? (ushort)d : GetGrH(SSP_PM1);
        }

        private void WritePm1(ushort d)
        {
            if (PmIo(1, 1, d) != 0xFFFFFFFFu) return;
            SetGrH(SSP_PM1, d);
        }

        private ushort ReadPm2()
        {
            uint d = PmIo(2, 0, 0);
            return (d != 0xFFFFFFFFu) ? (ushort)d : GetGrH(SSP_PM2);
        }

        private void WritePm2(ushort d)
        {
            if (PmIo(2, 1, d) != 0xFFFFFFFFu) return;
            SetGrH(SSP_PM2, d);
        }

        private ushort ReadXst()
        {
            uint d = PmIo(3, 0, 0);
            return (d != 0xFFFFFFFFu) ? (ushort)d : GetGrH(SSP_XST);
        }

        private void WriteXst(ushort d)
        {
            if (PmIo(3, 1, d) != 0xFFFFFFFFu) return;
            SetGrH(SSP_PM0, (ushort)(GetGrH(SSP_PM0) | 1));
            SetGrH(SSP_XST, d);
        }

        private ushort ReadPm4()
        {
            uint d = PmIo(4, 0, 0);
            if (d == 0)
            {
                if (_lastPcWord == 0x042A) _emuStatus |= SSP_WAIT_30FE08;
                else if (_lastPcWord == 0x2789) _emuStatus |= SSP_WAIT_30FE06;
            }
            return (d != 0xFFFFFFFFu) ? (ushort)d : GetGrH(SSP_PM4);
        }

        private void WritePm4(ushort d)
        {
            if (PmIo(4, 1, d) != 0xFFFFFFFFu) return;
            SetGrH(SSP_PM4, d);
        }

        private ushort ReadPmc()
        {
            ushort l = GetGrL(SSP_PMC);
            if ((_emuStatus & SSP_PMC_HAVE_ADDR) != 0)
            {
                _emuStatus |= SSP_PMC_SET;
                _emuStatus &= ~SSP_PMC_HAVE_ADDR;
                return (ushort)(((l << 4) & 0xFFF0) | ((l >> 4) & 0x0F));
            }
            else
            {
                _emuStatus |= SSP_PMC_HAVE_ADDR;
                return l;
            }
        }

        private void WritePmc(ushort d)
        {
            if ((_emuStatus & SSP_PMC_HAVE_ADDR) != 0)
            {
                _emuStatus |= SSP_PMC_SET;
                _emuStatus &= ~SSP_PMC_HAVE_ADDR;
                SetGrH(SSP_PMC, d);
            }
            else
            {
                _emuStatus |= SSP_PMC_HAVE_ADDR;
                SetGrL(SSP_PMC, d);
            }
        }

        private ushort RegRead(int r)
        {
            if (r <= 4) return GetGrH(r);
            switch (r)
            {
                case SSP_STACK: return ReadStack();
                case SSP_PC: return (ushort)_pc;
                case SSP_P: UpdateP(); return GetGrH(SSP_P);
                case SSP_PM0: return ReadPm0();
                case SSP_PM1: return ReadPm1();
                case SSP_PM2: return ReadPm2();
                case SSP_XST: return ReadXst();
                case SSP_PM4: return ReadPm4();
                case SSP_PMC: return ReadPmc();
                case SSP_AL:
                    if (_lastOp == 0x000F) _emuStatus &= ~(SSP_PMC_SET | SSP_PMC_HAVE_ADDR);
                    return GetGrL(SSP_A);
                default: return 0;
            }
        }

        private void RegWrite(int r, ushort d, ref int cycles)
        {
            if (r > 0 && r < 4)
            {
                SetGrH(r, d);
                return;
            }
            switch (r)
            {
                case SSP_ST: SetGrH(SSP_ST, d); break;
                case SSP_STACK: WriteStack(d); break;
                case SSP_PC: _pc = d; cycles--; break;
                case SSP_PM0: WritePm0(d); break;
                case SSP_PM1: WritePm1(d); break;
                case SSP_PM2: WritePm2(d); break;
                case SSP_XST: WriteXst(d); break;
                case SSP_PM4: WritePm4(d); break;
                case SSP_PMC: WritePmc(d); break;
                case SSP_AL: SetGrL(SSP_A, d); break;
            }
        }

        private ushort Ptr1Read(int ri, int isj2, int modi3)
        {
            int t = ri | isj2 | modi3;
            int bankBase = ((t & 4) != 0) ? 256 : 0;
            int pIdx = t & 7;
            int reg3 = t & 3;
            int mod = (t >> 3) & 3;

            if (reg3 == 3)
            {
                return _ram[bankBase + mod];
            }

            byte p = _ptr[pIdx];
            ushort val = _ram[bankBase + p];

            if (mod == 1)
            {
                _ptr[pIdx] = (byte)(p + 1);
            }
            else if (mod == 2)
            {
                int rpl = GetGrH(SSP_ST) & 7;
                if (rpl == 0) _ptr[pIdx] = (byte)(p - 1);
                else
                {
                    int mask = (1 << rpl) - 1;
                    _ptr[pIdx] = (byte)((p & ~mask) | ((p - 1) & mask));
                }
            }
            else if (mod == 3)
            {
                int rpl = GetGrH(SSP_ST) & 7;
                if (rpl == 0) _ptr[pIdx] = (byte)(p + 1);
                else
                {
                    int mask = (1 << rpl) - 1;
                    _ptr[pIdx] = (byte)((p & ~mask) | ((p + 1) & mask));
                }
            }

            return val;
        }

        private void Ptr1Write(int op, ushort d)
        {
            int t = (op & 3) | ((op >> 6) & 4) | ((op << 1) & 0x18);
            int bankBase = ((t & 4) != 0) ? 256 : 0;
            int pIdx = t & 7;
            int reg3 = t & 3;
            int mod = (t >> 3) & 3;

            if (reg3 == 3)
            {
                _ram[bankBase + mod] = d;
                return;
            }

            byte p = _ptr[pIdx];
            _ram[bankBase + p] = d;
            if (mod == 1 || mod == 3) _ptr[pIdx] = (byte)(p + 1);
            else if (mod == 2) _ptr[pIdx] = (byte)(p - 1);
        }

        private ushort Ptr2Read(int op)
        {
            int t = (op & 3) | ((op >> 6) & 4) | ((op << 1) & 0x18);
            int bankBase = ((t & 4) != 0) ? 256 : 0;
            int pIdx = t & 7;
            int reg3 = t & 3;
            int mod = (t >> 3) & 3;

            ushort mv;
            if (reg3 == 3)
            {
                int idx = bankBase + mod;
                mv = _ram[idx];
                _ram[idx] = (ushort)(mv + 1);
            }
            else if (mod == 0)
            {
                int idx = bankBase + _ptr[pIdx];
                mv = _ram[idx];
                _ram[idx] = (ushort)(mv + 1);
            }
            else
            {
                return 0;
            }

            return IramRom[mv];
        }

        private void ExecAlu32(int opGroup, uint val32)
        {
            switch (opGroup)
            {
                case 0x10: _gr[SSP_A] -= val32; UpdateLzvn(); break;
                case 0x30:
                    {
                        uint t = _gr[SSP_A] - val32;
                        uint st = GetGrH(SSP_ST) & ~(SSP_FLAG_L | SSP_FLAG_Z | SSP_FLAG_V | SSP_FLAG_N);
                        if (t == 0) st |= SSP_FLAG_Z;
                        else st |= (t >> 16) & SSP_FLAG_N;
                        SetGrH(SSP_ST, (ushort)st);
                        break;
                    }
                case 0x40: _gr[SSP_A] += val32; UpdateLzvn(); break;
                case 0x50: _gr[SSP_A] &= val32; UpdateAccZn(); break;
                case 0x60: _gr[SSP_A] |= val32; UpdateAccZn(); break;
                case 0x70: _gr[SSP_A] ^= val32; UpdateAccZn(); break;
            }
        }

        public void Run(int cycles)
        {
            if (!Active) return;

            int gCycles = cycles;
            do
            {
                _lastPcWord = _pc & 0xFFFFu;
                ushort op = IramRom[_lastPcWord];
                _pc = (_pc + 1u) & 0xFFFFu;
                _lastOp = op;

                int major = op >> 9;
                switch (major)
                {
                    case 0x00: // ld d, s
                        if (op == 0) break;
                        if (op == ((SSP_A << 4) | SSP_P))
                        {
                            UpdateP();
                            _gr[SSP_A] = _gr[SSP_P];
                        }
                        else
                        {
                            ushort v = RegRead(op & 0x0F);
                            RegWrite((op >> 4) & 0x0F, v, ref gCycles);
                        }
                        break;

                    case 0x01: // ld d, (ri)
                        {
                            ushort v = Ptr1Read(op & 3, (op >> 6) & 4, (op << 1) & 0x18);
                            RegWrite((op >> 4) & 0x0F, v, ref gCycles);
                            break;
                        }

                    case 0x02: // ld (ri), s
                        {
                            ushort v = RegRead((op >> 4) & 0x0F);
                            Ptr1Write(op, v);
                            break;
                        }

                    case 0x04: // ldi d, imm
                        {
                            ushort imm = IramRom[_pc & 0xFFFFu];
                            _pc = (_pc + 1u) & 0xFFFFu;
                            RegWrite((op >> 4) & 0x0F, imm, ref gCycles);
                            break;
                        }

                    case 0x05: // ld d, ((ri))
                        {
                            ushort v = Ptr2Read(op);
                            RegWrite((op >> 4) & 0x0F, v, ref gCycles);
                            break;
                        }

                    case 0x06: // ldi (ri), imm
                        {
                            ushort imm = IramRom[_pc & 0xFFFFu];
                            _pc = (_pc + 1u) & 0xFFFFu;
                            Ptr1Write(op, imm);
                            break;
                        }

                    case 0x07: // ld adr, a
                        _ram[op & 0x1FF] = GetGrH(SSP_A);
                        break;

                    case 0x09: // ld d, ri
                        {
                            ushort v = _ptr[(op & 3) | ((op >> 6) & 4)];
                            RegWrite((op >> 4) & 0x0F, v, ref gCycles);
                            break;
                        }

                    case 0x0A: // ld ri, s
                        _ptr[(op & 3) | ((op >> 6) & 4)] = (byte)RegRead((op >> 4) & 0x0F);
                        break;

                    case 0x0C:
                    case 0x0D:
                    case 0x0E:
                    case 0x0F: // ldi ri, simm
                        _ptr[(op >> 8) & 7] = (byte)op;
                        break;

                    case 0x24: // call cond, addr
                        {
                            ushort target = IramRom[_pc & 0xFFFFu];
                            _pc = (_pc + 1u) & 0xFFFFu;
                            if (CheckCond(op))
                            {
                                WriteStack((ushort)_pc);
                                _pc = target;
                                gCycles--;
                            }
                            break;
                        }

                    case 0x25: // ld d, (a)
                        {
                            ushort v = IramRom[GetGrH(SSP_A)];
                            RegWrite((op >> 4) & 0x0F, v, ref gCycles);
                            break;
                        }

                    case 0x26: // bra cond, addr
                        {
                            ushort target = IramRom[_pc & 0xFFFFu];
                            _pc = (_pc + 1u) & 0xFFFFu;
                            if (CheckCond(op))
                            {
                                _pc = target;
                                gCycles--;
                            }
                            break;
                        }

                    case 0x48: // mod cond, op
                        if (CheckCond(op))
                        {
                            int a32 = (int)_gr[SSP_A];
                            switch (op & 7)
                            {
                                case 2: _gr[SSP_A] = (uint)(a32 >> 1); break;
                                case 3: _gr[SSP_A] = (uint)(a32 << 1); break;
                                case 6: _gr[SSP_A] = (uint)(-a32); break;
                                case 7: if (a32 < 0) _gr[SSP_A] = (uint)(-a32); break;
                                default: UnhandledModCount++; break;
                            }
                            UpdateAccZn();
                        }
                        break;

                    case 0x1B: // mpys
                        UpdateP();
                        _gr[SSP_A] -= _gr[SSP_P];
                        UpdateAccZn();
                        SetGrH(SSP_X, Ptr1Read(op & 3, 0, (op << 1) & 0x18));
                        SetGrH(SSP_Y, Ptr1Read((op >> 4) & 3, 4, (op >> 3) & 0x18));
                        break;

                    case 0x4B: // mpya
                        UpdateP();
                        _gr[SSP_A] += _gr[SSP_P];
                        UpdateAccZn();
                        SetGrH(SSP_X, Ptr1Read(op & 3, 0, (op << 1) & 0x18));
                        SetGrH(SSP_Y, Ptr1Read((op >> 4) & 3, 4, (op >> 3) & 0x18));
                        break;

                    case 0x5B: // mld
                        _gr[SSP_A] = 0;
                        SetGrH(SSP_ST, (ushort)(GetGrH(SSP_ST) & 0x0FFF));
                        SetGrH(SSP_X, Ptr1Read(op & 3, 0, (op << 1) & 0x18));
                        SetGrH(SSP_Y, Ptr1Read((op >> 4) & 3, 4, (op >> 3) & 0x18));
                        break;

                    // ALU OP a, s
                    case 0x10:
                    case 0x30:
                    case 0x40:
                    case 0x50:
                    case 0x60:
                    case 0x70:
                        {
                            int src = op & 0x0F;
                            if (src == SSP_P)
                            {
                                UpdateP();
                                ExecAlu32(major, _gr[SSP_P]);
                            }
                            else if (src == SSP_A)
                            {
                                ExecAlu32(major, _gr[SSP_A]);
                            }
                            else
                            {
                                ExecAlu32(major, (uint)RegRead(src) << 16);
                            }
                            break;
                        }

                    // ALU OP a, (ri)
                    case 0x11:
                    case 0x31:
                    case 0x41:
                    case 0x51:
                    case 0x61:
                    case 0x71:
                        {
                            ushort v = Ptr1Read(op & 3, (op >> 6) & 4, (op << 1) & 0x18);
                            ExecAlu32(major - 1, (uint)v << 16);
                            break;
                        }

                    // ALU OP a, adr
                    case 0x03:
                        SetGrH(SSP_A, _ram[op & 0x1FF]);
                        break;
                    case 0x13:
                    case 0x33:
                    case 0x43:
                    case 0x53:
                    case 0x63:
                    case 0x73:
                        {
                            ushort v = _ram[op & 0x1FF];
                            ExecAlu32(major - 3, (uint)v << 16);
                            break;
                        }

                    // ALU OP a, imm
                    case 0x14:
                    case 0x34:
                    case 0x44:
                    case 0x54:
                    case 0x64:
                    case 0x74:
                        {
                            ushort imm = IramRom[_pc & 0xFFFFu];
                            _pc = (_pc + 1u) & 0xFFFFu;
                            ExecAlu32(major - 4, (uint)imm << 16);
                            break;
                        }

                    // ALU OP a, ((ri))
                    case 0x15:
                    case 0x35:
                    case 0x45:
                    case 0x55:
                    case 0x65:
                    case 0x75:
                        {
                            ushort v = Ptr2Read(op);
                            ExecAlu32(major - 5, (uint)v << 16);
                            break;
                        }

                    // ALU OP a, ri
                    case 0x19:
                    case 0x39:
                    case 0x49:
                    case 0x59:
                    case 0x69:
                    case 0x79:
                        {
                            ushort v = _ptr[(op & 3) | ((op >> 6) & 4)];
                            ExecAlu32(major - 9, (uint)v << 16);
                            break;
                        }

                    // ALU OP a, simm
                    case 0x1C:
                    case 0x3C:
                    case 0x4C:
                    case 0x5C:
                    case 0x6C:
                    case 0x7C:
                        ExecAlu32(major - 12, (uint)(op & 0xFF) << 16);
                        break;

                    default:
                        UnhandledOpCount++;
                        LastUnhandledOp = op;
                        break;
                }
            }
            while (--gCycles > 0 && (_emuStatus & SSP_WAIT_MASK) == 0);

            _cyclesThisFrame += (cycles - gCycles);
            UpdateP();
            SetGrH(SSP_PC, (ushort)_pc);
        }
    }
}
