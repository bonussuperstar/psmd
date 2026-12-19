using System;

namespace Psmd.Core
{
    public class Cpu68k
    {
        public readonly uint[] D = new uint[8];
        public readonly uint[] A = new uint[8];
        public uint PC;
        public ushort SR;
        public uint USP;
        public uint SSP;
        public bool Stopped;
        public int InterruptLevel; // 0..7 pending external IRQ

        private readonly IMemoryBus _bus;

        // SR bits: T(15) S(13) I2..I0(10..8) X(4) N(3) Z(2) V(1) C(0)
        private const ushort SR_C = 0x0001;
        private const ushort SR_V = 0x0002;
        private const ushort SR_Z = 0x0004;
        private const ushort SR_N = 0x0008;
        private const ushort SR_X = 0x0010;
        private const ushort SR_S = 0x2000;
        private const ushort SR_T = 0x8000;

        public Cpu68k(IMemoryBus bus)
        {
            _bus = bus;
            Reset();
        }

        public bool FlagC { get { return (SR & SR_C) != 0; } set { if (value) SR |= SR_C; else SR &= unchecked((ushort)~SR_C); } }
        public bool FlagV { get { return (SR & SR_V) != 0; } set { if (value) SR |= SR_V; else SR &= unchecked((ushort)~SR_V); } }
        public bool FlagZ { get { return (SR & SR_Z) != 0; } set { if (value) SR |= SR_Z; else SR &= unchecked((ushort)~SR_Z); } }
        public bool FlagN { get { return (SR & SR_N) != 0; } set { if (value) SR |= SR_N; else SR &= unchecked((ushort)~SR_N); } }
        public bool FlagX { get { return (SR & SR_X) != 0; } set { if (value) SR |= SR_X; else SR &= unchecked((ushort)~SR_X); } }
        public bool Supervisor { get { return (SR & SR_S) != 0; } }
        public int IplMask { get { return (SR >> 8) & 7; } }

        public void Reset()
        {
            for (int i = 0; i < 8; i++) { D[i] = 0; A[i] = 0; }
            SR = 0x2700;
            SSP = _bus.Read32(0);
            PC = _bus.Read32(4);
            A[7] = SSP;
            USP = 0;
            Stopped = false;
            InterruptLevel = 0;
        }

        private void SetSR(ushort newSr)
        {
            bool wasSup = Supervisor;
            bool nowSup = (newSr & SR_S) != 0;
            if (wasSup && !nowSup)
            {
                SSP = A[7];
                A[7] = USP;
            }
            else if (!wasSup && nowSup)
            {
                USP = A[7];
                A[7] = SSP;
            }
            SR = (ushort)(newSr & 0xA71F);
        }

        private ushort FetchWord()
        {
            ushort w = _bus.Read16(PC);
            PC += 2;
            return w;
        }

        private uint FetchLong()
        {
            uint l = _bus.Read32(PC);
            PC += 4;
            return l;
        }

        private void Push16(ushort v) { A[7] -= 2; _bus.Write16(A[7], v); }
        private void Push32(uint v) { A[7] -= 4; _bus.Write32(A[7], v); }
        private ushort Pop16() { ushort v = _bus.Read16(A[7]); A[7] += 2; return v; }
        private uint Pop32() { uint v = _bus.Read32(A[7]); A[7] += 4; return v; }

        private void RaiseException(int vector, int newIpl)
        {
            Stopped = false;
            ushort oldSr = SR;
            if (!Supervisor)
            {
                USP = A[7];
                A[7] = SSP;
            }
            SR = (ushort)((oldSr & ~SR_T) | SR_S);
            if (newIpl >= 0)
            {
                SR = (ushort)((SR & ~0x0700) | ((newIpl & 7) << 8));
            }
            Push32(PC);
            Push16(oldSr);
            PC = _bus.Read32((uint)(vector * 4));
        }

        public int CheckAndServiceInterrupts()
        {
            if (InterruptLevel > 0 && (InterruptLevel == 7 || InterruptLevel > IplMask))
            {
                int lvl = InterruptLevel;
                InterruptLevel = 0;
                RaiseException(24 + lvl, lvl);
                return 44;
            }
            return 0;
        }

        public int Step()
        {
            int irqCycles = CheckAndServiceInterrupts();
            if (irqCycles > 0) return irqCycles;
            if (Stopped) return 4;

            ushort op = FetchWord();
            int group = (op >> 12) & 0x0F;

            switch (group)
            {
                case 0x0: return ExecGroup0(op);
                case 0x1: return ExecMove(op, 1);
                case 0x2: return ExecMove(op, 4);
                case 0x3: return ExecMove(op, 2);
                case 0x4: return ExecGroup4(op);
                case 0x5: return ExecGroup5(op);
                case 0x6: return ExecBcc(op);
                case 0x7: return ExecMoveq(op);
                case 0x8: return ExecGroup8(op);
                case 0x9: return ExecSubGroup(op);
                case 0xA: RaiseException(10, -1); return 34; // Line-A
                case 0xB: return ExecCmpEorGroup(op);
                case 0xC: return ExecGroupC(op);
                case 0xD: return ExecAddGroup(op);
                case 0xE: return ExecShiftGroup(op);
                case 0xF: RaiseException(11, -1); return 34; // Line-F
            }
            return 4;
        }

        // =====================================================================
        // Effective Addressing Helpers (size: 1, 2, 4)
        // =====================================================================

        private struct EaLoc
        {
            public bool IsRegD;
            public bool IsRegA;
            public int Reg;
            public uint Addr;
            public uint ImmVal;
            public bool IsImm;
        }

        private EaLoc ResolveEa(int mode, int reg, int size, bool writeOnlyControl)
        {
            EaLoc loc = new EaLoc();
            switch (mode)
            {
                case 0:
                    loc.IsRegD = true; loc.Reg = reg;
                    return loc;
                case 1:
                    loc.IsRegA = true; loc.Reg = reg;
                    return loc;
                case 2:
                    loc.Addr = A[reg];
                    return loc;
                case 3: // (An)+
                    loc.Addr = A[reg];
                    A[reg] += (uint)((size == 1 && reg == 7) ? 2 : size);
                    return loc;
                case 4: // -(An)
                    A[reg] -= (uint)((size == 1 && reg == 7) ? 2 : size);
                    loc.Addr = A[reg];
                    return loc;
                case 5: // (d16, An)
                    {
                        short d16 = (short)FetchWord();
                        loc.Addr = (uint)(A[reg] + d16);
                        return loc;
                    }
                case 6: // (d8, An, Xn)
                    {
                        ushort ext = FetchWord();
                        loc.Addr = CalcIndexedEa(A[reg], ext);
                        return loc;
                    }
                default: // mode 7
                    switch (reg)
                    {
                        case 0:
                            loc.Addr = (uint)(int)(short)FetchWord();
                            return loc;
                        case 1:
                            loc.Addr = FetchLong();
                            return loc;
                        case 2:
                            {
                                uint basePc = PC;
                                short d16 = (short)FetchWord();
                                loc.Addr = (uint)(basePc + d16);
                                return loc;
                            }
                        case 3:
                            {
                                uint basePc = PC;
                                ushort ext = FetchWord();
                                loc.Addr = CalcIndexedEa(basePc, ext);
                                return loc;
                            }
                        case 4:
                            loc.IsImm = true;
                            if (size == 1) loc.ImmVal = (byte)(FetchWord() & 0xFF);
                            else if (size == 2) loc.ImmVal = FetchWord();
                            else loc.ImmVal = FetchLong();
                            return loc;
                    }
                    return loc;
            }
        }

        private uint CalcIndexedEa(uint baseAddr, ushort ext)
        {
            sbyte d8 = (sbyte)(ext & 0xFF);
            int xReg = (ext >> 12) & 7;
            bool isA = (ext & 0x8000) != 0;
            bool isLong = (ext & 0x0800) != 0;
            uint raw = isA ? A[xReg] : D[xReg];
            int idx = isLong ? (int)raw : (short)raw;
            return (uint)((int)baseAddr + d8 + idx);
        }

        private uint ReadEaValue(EaLoc loc, int size)
        {
            if (loc.IsImm) return loc.ImmVal;
            if (loc.IsRegD) return MaskSize(D[loc.Reg], size);
            if (loc.IsRegA) return MaskSize(A[loc.Reg], size);
            if (size == 1) return _bus.Read8(loc.Addr);
            if (size == 2) return _bus.Read16(loc.Addr);
            return _bus.Read32(loc.Addr);
        }

        private void WriteEaValue(EaLoc loc, int size, uint val)
        {
            if (loc.IsRegD)
            {
                if (size == 1) D[loc.Reg] = (D[loc.Reg] & 0xFFFFFF00u) | (val & 0xFFu);
                else if (size == 2) D[loc.Reg] = (D[loc.Reg] & 0xFFFF0000u) | (val & 0xFFFFu);
                else D[loc.Reg] = val;
            }
            else if (loc.IsRegA)
            {
                if (size == 2) A[loc.Reg] = (uint)(int)(short)val;
                else A[loc.Reg] = val;
            }
            else if (!loc.IsImm)
            {
                if (size == 1) _bus.Write8(loc.Addr, (byte)val);
                else if (size == 2) _bus.Write16(loc.Addr, (ushort)val);
                else _bus.Write32(loc.Addr, val);
            }
        }

        private static uint MaskSize(uint v, int size)
        {
            if (size == 1) return v & 0xFFu;
            if (size == 2) return v & 0xFFFFu;
            return v;
        }

        private static uint MsbMask(int size)
        {
            if (size == 1) return 0x80u;
            if (size == 2) return 0x8000u;
            return 0x80000000u;
        }

        private static uint FullMask(int size)
        {
            if (size == 1) return 0xFFu;
            if (size == 2) return 0xFFFFu;
            return 0xFFFFFFFFu;
        }

        private void SetNZ(uint res, int size)
        {
            uint r = MaskSize(res, size);
            FlagZ = (r == 0);
            FlagN = (r & MsbMask(size)) != 0;
        }

        private uint DoAdd(uint src, uint dst, int size, bool withX, bool updateX)
        {
            uint mask = FullMask(size);
            uint msb = MsbMask(size);
            ulong s = MaskSize(src, size);
            ulong d = MaskSize(dst, size);
            ulong x = (withX && FlagX) ? 1UL : 0UL;
            ulong sum = s + d + x;
            uint res = (uint)(sum & mask);

            bool carry = sum > mask;
            bool ovf = (((s ^ res) & (d ^ res) & msb) != 0);
            FlagC = carry;
            if (updateX) FlagX = carry;
            FlagV = ovf;
            FlagN = (res & msb) != 0;
            if (withX) { if (res != 0) FlagZ = false; }
            else FlagZ = (res == 0);
            return res;
        }

        private uint DoSub(uint src, uint dst, int size, bool withX, bool updateX)
        {
            uint mask = FullMask(size);
            uint msb = MsbMask(size);
            ulong s = MaskSize(src, size);
            ulong d = MaskSize(dst, size);
            ulong x = (withX && FlagX) ? 1UL : 0UL;
            ulong diff = d - s - x;
            uint res = (uint)(diff & mask);

            bool borrow = (d < (s + x));
            bool ovf = (((d ^ s) & (d ^ res) & msb) != 0);
            FlagC = borrow;
            if (updateX) FlagX = borrow;
            FlagV = ovf;
            FlagN = (res & msb) != 0;
            if (withX) { if (res != 0) FlagZ = false; }
            else FlagZ = (res == 0);
            return res;
        }

        private bool EvalCond(int cc)
        {
            switch (cc & 15)
            {
                case 0: return true;
                case 1: return false;
                case 2: return !FlagC && !FlagZ; // HI
                case 3: return FlagC || FlagZ;   // LS
                case 4: return !FlagC;           // CC
                case 5: return FlagC;            // CS
                case 6: return !FlagZ;           // NE
                case 7: return FlagZ;            // EQ
                case 8: return !FlagV;           // VC
                case 9: return FlagV;            // VS
                case 10: return !FlagN;          // PL
                case 11: return FlagN;           // MI
                case 12: return FlagN == FlagV;  // GE
                case 13: return FlagN != FlagV;  // LT
                case 14: return !FlagZ && (FlagN == FlagV); // GT
                default: return FlagZ || (FlagN != FlagV);  // LE
            }
        }

        private static int DecodeSize012(int s)
        {
            if (s == 0) return 1;
            if (s == 1) return 2;
            return 4;
        }

        // =====================================================================
        // Group 0: Immediate / Bit / MOVEP
        // =====================================================================
        private int ExecGroup0(ushort op)
        {
            // Bit ops with dynamic Dn: 0000 rrr 1xx mmm rrr
            if ((op & 0x0100) != 0)
            {
                int mode = (op >> 3) & 7;
                int reg = op & 7;
                if (mode == 1)
                {
                    // MOVEP
                    int dReg = (op >> 9) & 7;
                    short d16 = (short)FetchWord();
                    uint addr = (uint)(A[reg] + d16);
                    bool memToReg = (op & 0x0080) == 0;
                    bool isLong = (op & 0x0040) != 0;
                    if (memToReg)
                    {
                        if (isLong)
                        {
                            uint v = ((uint)_bus.Read8(addr) << 24) | ((uint)_bus.Read8(addr + 2) << 16) |
                                     ((uint)_bus.Read8(addr + 4) << 8) | _bus.Read8(addr + 6);
                            D[dReg] = v;
                        }
                        else
                        {
                            ushort v = (ushort)((_bus.Read8(addr) << 8) | _bus.Read8(addr + 2));
                            D[dReg] = (D[dReg] & 0xFFFF0000u) | v;
                        }
                    }
                    else
                    {
                        uint v = D[dReg];
                        if (isLong)
                        {
                            _bus.Write8(addr, (byte)(v >> 24));
                            _bus.Write8(addr + 2, (byte)(v >> 16));
                            _bus.Write8(addr + 4, (byte)(v >> 8));
                            _bus.Write8(addr + 6, (byte)v);
                        }
                        else
                        {
                            _bus.Write8(addr, (byte)(v >> 8));
                            _bus.Write8(addr + 2, (byte)v);
                        }
                    }
                    return isLong ? 24 : 16;
                }

                int bitOp = (op >> 6) & 3;
                int bitNum = (int)(D[(op >> 9) & 7] & ((mode == 0) ? 31u : 7u));
                int sz = (mode == 0) ? 4 : 1;
                EaLoc loc = ResolveEa(mode, reg, sz, false);
                uint val = ReadEaValue(loc, sz);
                FlagZ = ((val & (1u << bitNum)) == 0);
                if (bitOp == 1) WriteEaValue(loc, sz, val ^ (1u << bitNum));      // BCHG
                else if (bitOp == 2) WriteEaValue(loc, sz, val & ~(1u << bitNum)); // BCLR
                else if (bitOp == 3) WriteEaValue(loc, sz, val | (1u << bitNum));  // BSET
                return (mode == 0) ? 8 : 12;
            }

            // Static bit ops: 0000 1000 xx mmm rrr
            int sub = (op >> 8) & 0x0F;
            if (sub == 8)
            {
                int bitOp = (op >> 6) & 3;
                int mode = (op >> 3) & 7;
                int reg = op & 7;
                int bitNum = FetchWord() & ((mode == 0) ? 31 : 7);
                int sz = (mode == 0) ? 4 : 1;
                EaLoc loc = ResolveEa(mode, reg, sz, false);
                uint val = ReadEaValue(loc, sz);
                FlagZ = ((val & (1u << bitNum)) == 0);
                if (bitOp == 1) WriteEaValue(loc, sz, val ^ (1u << bitNum));
                else if (bitOp == 2) WriteEaValue(loc, sz, val & ~(1u << bitNum));
                else if (bitOp == 3) WriteEaValue(loc, sz, val | (1u << bitNum));
                return (mode == 0) ? 12 : 16;
            }

            // Immediate instructions: ORI(0), ANDI(2), SUBI(4), ADDI(6), EORI(10), CMPI(12)
            int szCode = (op >> 6) & 3;
            int size = DecodeSize012(szCode);
            int mode2 = (op >> 3) & 7;
            int reg2 = op & 7;

            // ORI/ANDI/EORI to CCR / SR
            if (mode2 == 7 && reg2 == 4 && (sub == 0 || sub == 2 || sub == 10))
            {
                ushort imm = FetchWord();
                if (szCode == 0) // CCR
                {
                    byte ccr = (byte)(SR & 0x1F);
                    if (sub == 0) ccr |= (byte)imm;
                    else if (sub == 2) ccr &= (byte)imm;
                    else ccr ^= (byte)imm;
                    SR = (ushort)((SR & 0xFFE0) | (ccr & 0x1F));
                }
                else // SR
                {
                    if (!Supervisor) { RaiseException(8, -1); return 34; }
                    ushort newSr = SR;
                    if (sub == 0) newSr |= imm;
                    else if (sub == 2) newSr &= imm;
                    else newSr ^= imm;
                    SetSR(newSr);
                }
                return 20;
            }

            uint immVal = (size == 4) ? FetchLong() : (uint)(FetchWord() & FullMask(size));
            EaLoc dst = ResolveEa(mode2, reg2, size, false);
            uint dstVal = ReadEaValue(dst, size);
            uint res = 0;

            switch (sub)
            {
                case 0: // ORI
                    res = dstVal | immVal;
                    SetNZ(res, size); FlagV = false; FlagC = false;
                    WriteEaValue(dst, size, res);
                    break;
                case 2: // ANDI
                    res = dstVal & immVal;
                    SetNZ(res, size); FlagV = false; FlagC = false;
                    WriteEaValue(dst, size, res);
                    break;
                case 4: // SUBI
                    res = DoSub(immVal, dstVal, size, false, true);
                    WriteEaValue(dst, size, res);
                    break;
                case 6: // ADDI
                    res = DoAdd(immVal, dstVal, size, false, true);
                    WriteEaValue(dst, size, res);
                    break;
                case 10: // EORI
                    res = dstVal ^ immVal;
                    SetNZ(res, size); FlagV = false; FlagC = false;
                    WriteEaValue(dst, size, res);
                    break;
                case 12: // CMPI
                    DoSub(immVal, dstVal, size, false, false);
                    break;
            }
            return (mode2 == 0) ? ((size == 4) ? 16 : 8) : ((size == 4) ? 20 : 12);
        }

        // =====================================================================
        // MOVE / MOVEA
        // =====================================================================
        private int ExecMove(ushort op, int size)
        {
            int srcMode = (op >> 3) & 7;
            int srcReg = op & 7;
            int dstReg = (op >> 9) & 7;
            int dstMode = (op >> 6) & 7;

            EaLoc src = ResolveEa(srcMode, srcReg, size, false);
            uint val = ReadEaValue(src, size);

            if (dstMode == 1) // MOVEA
            {
                A[dstReg] = (size == 2) ? (uint)(int)(short)val : val;
                return (size == 4) ? 12 : 8;
            }

            EaLoc dst = ResolveEa(dstMode, dstReg, size, true);
            WriteEaValue(dst, size, val);
            SetNZ(val, size);
            FlagV = false;
            FlagC = false;
            return (srcMode >= 2 || dstMode >= 2) ? ((size == 4) ? 16 : 12) : 4;
        }

        // =====================================================================
        // Group 4: Misc, LEA, PEA, MOVEM, JSR, JMP, RTS, RTE, etc.
        // =====================================================================
        private int ExecGroup4(ushort op)
        {
            // CHK / LEA (bit 8 == 1)
            if ((op & 0x0100) != 0)
            {
                int mode = (op >> 3) & 7;
                int reg = op & 7;
                int dstReg = (op >> 9) & 7;
                if ((op & 0x00C0) == 0x00C0)
                {
                    // LEA
                    EaLoc loc = ResolveEa(mode, reg, 4, false);
                    A[dstReg] = loc.Addr;
                    return 8;
                }
                else
                {
                    // CHK.W
                    EaLoc loc = ResolveEa(mode, reg, 2, false);
                    short bound = (short)ReadEaValue(loc, 2);
                    short val = (short)D[dstReg];
                    FlagN = val < 0;
                    if (val < 0 || val > bound) { RaiseException(6, -1); return 40; }
                    return 10;
                }
            }

            int sub = (op >> 8) & 0x0F;
            int m = (op >> 3) & 7;
            int r = op & 7;

            // Fixed opcodes
            if (op == 0x4E70) return 132; // RESET
            if (op == 0x4E71) return 4;   // NOP
            if (op == 0x4E72) { if (!Supervisor) { RaiseException(8, -1); return 34; } SetSR(FetchWord()); Stopped = true; return 4; } // STOP
            if (op == 0x4E73) { if (!Supervisor) { RaiseException(8, -1); return 34; } ushort sr = Pop16(); PC = Pop32(); SetSR(sr); return 20; } // RTE
            if (op == 0x4E75) { PC = Pop32(); return 16; } // RTS
            if (op == 0x4E76) { if (FlagV) RaiseException(7, -1); return 4; } // TRAPV
            if (op == 0x4E77) { ushort ccr = Pop16(); PC = Pop32(); SR = (ushort)((SR & 0xFFE0) | (ccr & 0x1F)); return 20; } // RTR

            if ((op & 0xFFF0) == 0x4E40) { RaiseException(32 + (op & 0x0F), -1); return 34; } // TRAP #n
            if ((op & 0xFFF8) == 0x4E50) { short disp = (short)FetchWord(); Push32(A[r]); A[r] = A[7]; A[7] = (uint)(A[7] + disp); return 16; } // LINK
            if ((op & 0xFFF8) == 0x4E58) { A[7] = A[r]; A[r] = Pop32(); return 12; } // UNLK
            if ((op & 0xFFF0) == 0x4E60)
            {
                if (!Supervisor) { RaiseException(8, -1); return 34; }
                if ((op & 8) != 0) A[r] = USP; else USP = A[r];
                return 4; // MOVE USP
            }

            if ((op & 0xFFC0) == 0x4E80) { EaLoc loc = ResolveEa(m, r, 4, false); Push32(PC); PC = loc.Addr; return 16; } // JSR
            if ((op & 0xFFC0) == 0x4EC0) { EaLoc loc = ResolveEa(m, r, 4, false); PC = loc.Addr; return 8; } // JMP

            if ((op & 0xFFF8) == 0x4840) // SWAP
            {
                uint v = D[r];
                v = (v >> 16) | (v << 16);
                D[r] = v;
                SetNZ(v, 4); FlagV = false; FlagC = false;
                return 4;
            }
            if ((op & 0xFF88) == 0x4880 && m == 0) // EXT.W / EXT.L
            {
                bool toLong = (op & 0x0040) != 0;
                if (toLong)
                {
                    uint v = (uint)(int)(short)D[r];
                    D[r] = v; SetNZ(v, 4);
                }
                else
                {
                    ushort v = (ushort)(short)(sbyte)D[r];
                    D[r] = (D[r] & 0xFFFF0000u) | v; SetNZ(v, 2);
                }
                FlagV = false; FlagC = false;
                return 4;
            }

            // MOVEM
            if ((op & 0xFB80) == 0x4880)
            {
                bool memToReg = (op & 0x0400) != 0;
                int size = ((op & 0x0040) != 0) ? 4 : 2;
                ushort mask = FetchWord();
                if (m == 4 && !memToReg) // -(An)
                {
                    for (int i = 0; i < 16; i++)
                    {
                        if ((mask & (1 << i)) != 0)
                        {
                            int regIdx = 15 - i;
                            uint val = (regIdx >= 8) ? A[regIdx - 8] : D[regIdx];
                            A[r] -= (uint)size;
                            if (size == 2) _bus.Write16(A[r], (ushort)val);
                            else _bus.Write32(A[r], val);
                        }
                    }
                    return 16;
                }
                else
                {
                    uint addr = (m == 3) ? A[r] : ResolveEa(m, r, size, false).Addr;
                    for (int i = 0; i < 16; i++)
                    {
                        if ((mask & (1 << i)) != 0)
                        {
                            if (memToReg)
                            {
                                uint val = (size == 2) ? (uint)(int)(short)_bus.Read16(addr) : _bus.Read32(addr);
                                if (i < 8) D[i] = val; else A[i - 8] = val;
                            }
                            else
                            {
                                uint val = (i < 8) ? D[i] : A[i - 8];
                                if (size == 2) _bus.Write16(addr, (ushort)val);
                                else _bus.Write32(addr, val);
                            }
                            addr += (uint)size;
                        }
                    }
                    if (m == 3 && memToReg) A[r] = addr;
                    return 16;
                }
            }

            if ((op & 0xFFC0) == 0x4840) { EaLoc loc = ResolveEa(m, r, 4, false); Push32(loc.Addr); return 12; } // PEA
            if (op == 0x4AFC) { RaiseException(4, -1); return 34; } // ILLEGAL

            int szCode = (op >> 6) & 3;
            if (szCode == 3)
            {
                if (sub == 0) { EaLoc loc = ResolveEa(m, r, 2, true); WriteEaValue(loc, 2, SR); return 8; } // MOVE from SR
                if (sub == 4) { EaLoc loc = ResolveEa(m, r, 2, false); ushort v = (ushort)ReadEaValue(loc, 2); SR = (ushort)((SR & 0xFFE0) | (v & 0x1F)); return 12; } // MOVE to CCR
                if (sub == 6) { if (!Supervisor) { RaiseException(8, -1); return 34; } EaLoc loc = ResolveEa(m, r, 2, false); SetSR((ushort)ReadEaValue(loc, 2)); return 12; } // MOVE to SR
                if (sub == 10) // TAS
                {
                    EaLoc loc = ResolveEa(m, r, 1, false);
                    byte v = (byte)ReadEaValue(loc, 1);
                    SetNZ(v, 1); FlagV = false; FlagC = false;
                    WriteEaValue(loc, 1, (uint)(v | 0x80));
                    return 14;
                }
                return 4;
            }

            int sz = DecodeSize012(szCode);
            if (sub == 0) // NEGX
            {
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ReadEaValue(loc, sz);
                WriteEaValue(loc, sz, DoSub(v, 0, sz, true, true));
                return 8;
            }
            if (sub == 2) // CLR
            {
                EaLoc loc = ResolveEa(m, r, sz, true);
                WriteEaValue(loc, sz, 0);
                FlagN = false; FlagZ = true; FlagV = false; FlagC = false;
                return 8;
            }
            if (sub == 4) // NEG
            {
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ReadEaValue(loc, sz);
                WriteEaValue(loc, sz, DoSub(v, 0, sz, false, true));
                return 8;
            }
            if (sub == 6) // NOT
            {
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ~ReadEaValue(loc, sz);
                SetNZ(v, sz); FlagV = false; FlagC = false;
                WriteEaValue(loc, sz, v);
                return 8;
            }
            if (sub == 8) // NBCD
            {
                EaLoc loc = ResolveEa(m, r, 1, false);
                byte v = (byte)ReadEaValue(loc, 1);
                WriteEaValue(loc, 1, BcdSub(v, 0));
                return 8;
            }
            if (sub == 10) // TST
            {
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ReadEaValue(loc, sz);
                SetNZ(v, sz); FlagV = false; FlagC = false;
                return 6;
            }
            return 4;
        }

        // =====================================================================
        // Group 5: ADDQ / SUBQ / Scc / DBcc
        // =====================================================================
        private int ExecGroup5(ushort op)
        {
            int szCode = (op >> 6) & 3;
            int m = (op >> 3) & 7;
            int r = op & 7;

            if (szCode == 3)
            {
                int cc = (op >> 8) & 15;
                if (m == 1) // DBcc
                {
                    short disp = (short)FetchWord();
                    if (!EvalCond(cc))
                    {
                        short cnt = (short)((short)D[r] - 1);
                        D[r] = (D[r] & 0xFFFF0000u) | (ushort)cnt;
                        if (cnt != -1)
                        {
                            PC = (uint)(PC - 2 + disp);
                            return 10;
                        }
                        return 14;
                    }
                    return 12;
                }
                else // Scc
                {
                    bool cond = EvalCond(cc);
                    EaLoc loc = ResolveEa(m, r, 1, true);
                    WriteEaValue(loc, 1, cond ? 0xFFu : 0x00u);
                    return (m == 0) ? (cond ? 6 : 4) : 8;
                }
            }

            int size = DecodeSize012(szCode);
            uint data = (uint)((op >> 9) & 7);
            if (data == 0) data = 8;
            bool isSub = (op & 0x0100) != 0;

            if (m == 1) // ADDQ/SUBQ to An
            {
                A[r] = isSub ? (A[r] - data) : (A[r] + data);
                return 8;
            }

            EaLoc dst = ResolveEa(m, r, size, false);
            uint val = ReadEaValue(dst, size);
            uint res = isSub ? DoSub(data, val, size, false, true) : DoAdd(data, val, size, false, true);
            WriteEaValue(dst, size, res);
            return (m == 0) ? ((size == 4) ? 8 : 4) : 12;
        }

        // =====================================================================
        // Group 6: Bcc / BRA / BSR
        // =====================================================================
        private int ExecBcc(ushort op)
        {
            int cc = (op >> 8) & 15;
            uint basePc = PC;
            int disp = (sbyte)(op & 0xFF);
            if (disp == 0) disp = (short)FetchWord();

            if (cc == 1) // BSR
            {
                Push32(PC);
                PC = (uint)(basePc + disp);
                return 18;
            }
            if (cc == 0 || EvalCond(cc))
            {
                PC = (uint)(basePc + disp);
                return 10;
            }
            return 8;
        }

        private int ExecMoveq(ushort op)
        {
            int reg = (op >> 9) & 7;
            uint val = (uint)(int)(sbyte)(op & 0xFF);
            D[reg] = val;
            SetNZ(val, 4); FlagV = false; FlagC = false;
            return 4;
        }

        // =====================================================================
        // Group 8: OR / DIVU / DIVS / SBCD
        // =====================================================================
        private int ExecGroup8(ushort op)
        {
            int opmode = (op >> 6) & 7;
            int dReg = (op >> 9) & 7;
            int m = (op >> 3) & 7;
            int r = op & 7;

            if (opmode == 3) // DIVU
            {
                EaLoc loc = ResolveEa(m, r, 2, false);
                ushort div = (ushort)ReadEaValue(loc, 2);
                if (div == 0) { RaiseException(5, -1); return 38; }
                uint q = D[dReg] / div;
                uint rem = D[dReg] % div;
                if (q > 0xFFFF) { FlagV = true; FlagC = false; return 140; }
                D[dReg] = (rem << 16) | (q & 0xFFFFu);
                SetNZ(q, 2); FlagV = false; FlagC = false;
                return 140;
            }
            if (opmode == 7) // DIVS
            {
                EaLoc loc = ResolveEa(m, r, 2, false);
                short div = (short)ReadEaValue(loc, 2);
                if (div == 0) { RaiseException(5, -1); return 38; }
                int dividend = (int)D[dReg];
                int q = dividend / div;
                int rem = dividend % div;
                if (q < -32768 || q > 32767) { FlagV = true; FlagC = false; return 158; }
                D[dReg] = (((uint)(ushort)(short)rem) << 16) | ((uint)(ushort)(short)q);
                SetNZ((uint)q, 2); FlagV = false; FlagC = false;
                return 158;
            }
            if ((op & 0x01F0) == 0x0100) // SBCD
            {
                bool mem = (op & 8) != 0;
                if (mem)
                {
                    A[r] -= (uint)((r == 7) ? 2 : 1);
                    A[dReg] -= (uint)((dReg == 7) ? 2 : 1);
                    byte res = BcdSub(_bus.Read8(A[r]), _bus.Read8(A[dReg]));
                    _bus.Write8(A[dReg], res);
                    return 18;
                }
                else
                {
                    byte res = BcdSub((byte)D[r], (byte)D[dReg]);
                    D[dReg] = (D[dReg] & 0xFFFFFF00u) | res;
                    return 6;
                }
            }

            int size = DecodeSize012(opmode & 3);
            bool dstMem = (opmode & 4) != 0;
            EaLoc ea = ResolveEa(m, r, size, false);
            if (dstMem)
            {
                uint res = ReadEaValue(ea, size) | MaskSize(D[dReg], size);
                SetNZ(res, size); FlagV = false; FlagC = false;
                WriteEaValue(ea, size, res);
                return 12;
            }
            else
            {
                uint res = MaskSize(D[dReg], size) | ReadEaValue(ea, size);
                SetNZ(res, size); FlagV = false; FlagC = false;
                WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, size, res);
                return 8;
            }
        }

        // =====================================================================
        // Group 9: SUB / SUBA / SUBX
        // =====================================================================
        private int ExecSubGroup(ushort op)
        {
            int opmode = (op >> 6) & 7;
            int dReg = (op >> 9) & 7;
            int m = (op >> 3) & 7;
            int r = op & 7;

            if (opmode == 3 || opmode == 7) // SUBA
            {
                int sz = (opmode == 3) ? 2 : 4;
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ReadEaValue(loc, sz);
                int sv = (sz == 2) ? (short)v : (int)v;
                A[dReg] = (uint)((int)A[dReg] - sv);
                return 8;
            }
            if ((op & 0x0130) == 0x0100 && m <= 1) // SUBX
            {
                int sz = DecodeSize012(opmode & 3);
                if (m == 1)
                {
                    A[r] -= (uint)((sz == 1 && r == 7) ? 2 : sz);
                    A[dReg] -= (uint)((sz == 1 && dReg == 7) ? 2 : sz);
                    uint sv = ReadEaValue(new EaLoc { Addr = A[r] }, sz);
                    uint dv = ReadEaValue(new EaLoc { Addr = A[dReg] }, sz);
                    WriteEaValue(new EaLoc { Addr = A[dReg] }, sz, DoSub(sv, dv, sz, true, true));
                    return 18;
                }
                uint resX = DoSub(D[r], D[dReg], sz, true, true);
                WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, sz, resX);
                return 6;
            }

            int size = DecodeSize012(opmode & 3);
            bool dstMem = (opmode & 4) != 0;
            EaLoc ea = ResolveEa(m, r, size, false);
            if (dstMem)
            {
                uint res = DoSub(D[dReg], ReadEaValue(ea, size), size, false, true);
                WriteEaValue(ea, size, res);
                return 12;
            }
            else
            {
                uint res = DoSub(ReadEaValue(ea, size), D[dReg], size, false, true);
                WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, size, res);
                return 8;
            }
        }

        // =====================================================================
        // Group B: CMP / CMPA / CMPM / EOR
        // =====================================================================
        private int ExecCmpEorGroup(ushort op)
        {
            int opmode = (op >> 6) & 7;
            int dReg = (op >> 9) & 7;
            int m = (op >> 3) & 7;
            int r = op & 7;

            if (opmode == 3 || opmode == 7) // CMPA
            {
                int sz = (opmode == 3) ? 2 : 4;
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ReadEaValue(loc, sz);
                uint sv = (sz == 2) ? (uint)(int)(short)v : v;
                DoSub(sv, A[dReg], 4, false, false);
                return 8;
            }

            int size = DecodeSize012(opmode & 3);
            if ((op & 0x0100) != 0)
            {
                if (m == 1) // CMPM
                {
                    uint inc = (uint)((size == 1 && r == 7) ? 2 : size);
                    uint a1 = A[r]; A[r] += inc;
                    uint inc2 = (uint)((size == 1 && dReg == 7) ? 2 : size);
                    uint a2 = A[dReg]; A[dReg] += inc2;
                    uint v1 = ReadEaValue(new EaLoc { Addr = a1 }, size);
                    uint v2 = ReadEaValue(new EaLoc { Addr = a2 }, size);
                    DoSub(v1, v2, size, false, false);
                    return 12;
                }
                // EOR
                EaLoc ea = ResolveEa(m, r, size, false);
                uint res = ReadEaValue(ea, size) ^ MaskSize(D[dReg], size);
                SetNZ(res, size); FlagV = false; FlagC = false;
                WriteEaValue(ea, size, res);
                return 8;
            }
            else
            {
                // CMP
                EaLoc ea = ResolveEa(m, r, size, false);
                DoSub(ReadEaValue(ea, size), D[dReg], size, false, false);
                return 6;
            }
        }

        // =====================================================================
        // Group C: AND / MULU / MULS / ABCD / EXG
        // =====================================================================
        private int ExecGroupC(ushort op)
        {
            int opmode = (op >> 6) & 7;
            int dReg = (op >> 9) & 7;
            int m = (op >> 3) & 7;
            int r = op & 7;

            if (opmode == 3) // MULU
            {
                EaLoc loc = ResolveEa(m, r, 2, false);
                uint res = (D[dReg] & 0xFFFFu) * (ReadEaValue(loc, 2) & 0xFFFFu);
                D[dReg] = res;
                SetNZ(res, 4); FlagV = false; FlagC = false;
                return 70;
            }
            if (opmode == 7) // MULS
            {
                EaLoc loc = ResolveEa(m, r, 2, false);
                int res = (short)D[dReg] * (short)ReadEaValue(loc, 2);
                D[dReg] = (uint)res;
                SetNZ((uint)res, 4); FlagV = false; FlagC = false;
                return 70;
            }
            if ((op & 0x01F0) == 0x0100) // ABCD
            {
                if ((op & 8) != 0)
                {
                    A[r] -= (uint)((r == 7) ? 2 : 1);
                    A[dReg] -= (uint)((dReg == 7) ? 2 : 1);
                    byte res = BcdAdd(_bus.Read8(A[r]), _bus.Read8(A[dReg]));
                    _bus.Write8(A[dReg], res);
                    return 18;
                }
                else
                {
                    byte res = BcdAdd((byte)D[r], (byte)D[dReg]);
                    D[dReg] = (D[dReg] & 0xFFFFFF00u) | res;
                    return 6;
                }
            }
            if ((op & 0x0130) == 0x0100 && (opmode == 5 || opmode == 6)) // EXG
            {
                int exMode = (op >> 3) & 0x1F;
                if (exMode == 0x08) { uint t = D[dReg]; D[dReg] = D[r]; D[r] = t; return 6; }
                if (exMode == 0x09) { uint t = A[dReg]; A[dReg] = A[r]; A[r] = t; return 6; }
                if (exMode == 0x11) { uint t = D[dReg]; D[dReg] = A[r]; A[r] = t; return 6; }
            }

            int size = DecodeSize012(opmode & 3);
            bool dstMem = (opmode & 4) != 0;
            EaLoc ea = ResolveEa(m, r, size, false);
            if (dstMem)
            {
                uint res = ReadEaValue(ea, size) & MaskSize(D[dReg], size);
                SetNZ(res, size); FlagV = false; FlagC = false;
                WriteEaValue(ea, size, res);
                return 12;
            }
            else
            {
                uint res = MaskSize(D[dReg], size) & ReadEaValue(ea, size);
                SetNZ(res, size); FlagV = false; FlagC = false;
                WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, size, res);
                return 8;
            }
        }

        // =====================================================================
        // Group D: ADD / ADDA / ADDX
        // =====================================================================
        private int ExecAddGroup(ushort op)
        {
            int opmode = (op >> 6) & 7;
            int dReg = (op >> 9) & 7;
            int m = (op >> 3) & 7;
            int r = op & 7;

            if (opmode == 3 || opmode == 7) // ADDA
            {
                int sz = (opmode == 3) ? 2 : 4;
                EaLoc loc = ResolveEa(m, r, sz, false);
                uint v = ReadEaValue(loc, sz);
                int sv = (sz == 2) ? (short)v : (int)v;
                A[dReg] = (uint)((int)A[dReg] + sv);
                return 8;
            }
            if ((op & 0x0130) == 0x0100 && m <= 1) // ADDX
            {
                int sz = DecodeSize012(opmode & 3);
                if (m == 1)
                {
                    A[r] -= (uint)((sz == 1 && r == 7) ? 2 : sz);
                    A[dReg] -= (uint)((sz == 1 && dReg == 7) ? 2 : sz);
                    uint sv = ReadEaValue(new EaLoc { Addr = A[r] }, sz);
                    uint dv = ReadEaValue(new EaLoc { Addr = A[dReg] }, sz);
                    WriteEaValue(new EaLoc { Addr = A[dReg] }, sz, DoAdd(sv, dv, sz, true, true));
                    return 18;
                }
                uint resX = DoAdd(D[r], D[dReg], sz, true, true);
                WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, sz, resX);
                return 6;
            }

            int size = DecodeSize012(opmode & 3);
            bool dstMem = (opmode & 4) != 0;
            EaLoc ea = ResolveEa(m, r, size, false);
            if (dstMem)
            {
                uint res = DoAdd(D[dReg], ReadEaValue(ea, size), size, false, true);
                WriteEaValue(ea, size, res);
                return 12;
            }
            else
            {
                uint res = DoAdd(ReadEaValue(ea, size), D[dReg], size, false, true);
                WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, size, res);
                return 8;
            }
        }

        // =====================================================================
        // Group E: Shift / Rotate
        // =====================================================================
        private int ExecShiftGroup(ushort op)
        {
            int szCode = (op >> 6) & 3;
            bool left = (op & 0x0100) != 0;

            if (szCode == 3)
            {
                // Memory shift/rotate by 1 (size = 2)
                int kind = (op >> 9) & 3;
                int m = (op >> 3) & 7;
                int r = op & 7;
                EaLoc loc = ResolveEa(m, r, 2, false);
                uint val = ReadEaValue(loc, 2);
                uint res = ShiftValue(val, 2, kind, left, 1);
                WriteEaValue(loc, 2, res);
                return 12;
            }

            int size = DecodeSize012(szCode);
            int kindReg = (op >> 3) & 3;
            int countField = (op >> 9) & 7;
            bool regCount = (op & 0x0020) != 0;
            int dReg = op & 7;
            int count = regCount ? (int)(D[countField] & 63u) : ((countField == 0) ? 8 : countField);

            uint cur = MaskSize(D[dReg], size);
            uint outVal = ShiftValue(cur, size, kindReg, left, count);
            WriteEaValue(new EaLoc { IsRegD = true, Reg = dReg }, size, outVal);
            return 6 + count * 2;
        }

        private uint ShiftValue(uint val, int size, int kind, bool left, int count)
        {
            // kind: 0=AS, 1=LS, 2=ROX, 3=RO
            uint mask = FullMask(size);
            uint msb = MsbMask(size);
            int bits = size * 8;
            uint v = val & mask;

            if (count == 0)
            {
                FlagC = (kind == 2) ? FlagX : false;
                FlagV = false;
                SetNZ(v, size);
                return v;
            }

            bool lastCarry = false;
            bool msbChanged = false;
            uint signBit = v & msb;

            for (int i = 0; i < count; i++)
            {
                if (left)
                {
                    bool outBit = (v & msb) != 0;
                    uint prevMsb = v & msb;
                    v = (v << 1) & mask;
                    if (kind == 2) { if (FlagX) v |= 1u; FlagX = outBit; }
                    else if (kind == 3) { if (outBit) v |= 1u; }
                    else { FlagX = outBit; }
                    lastCarry = outBit;
                    if ((v & msb) != prevMsb) msbChanged = true;
                }
                else
                {
                    bool outBit = (v & 1u) != 0;
                    v >>= 1;
                    if (kind == 0) { if (signBit != 0) v |= msb; FlagX = outBit; }
                    else if (kind == 1) { FlagX = outBit; }
                    else if (kind == 2) { if (FlagX) v |= msb; FlagX = outBit; }
                    else { if (outBit) v |= msb; }
                    lastCarry = outBit;
                }
            }

            FlagC = lastCarry;
            FlagV = (kind == 0 && left) ? msbChanged : false;
            SetNZ(v, size);
            return v;
        }

        private byte BcdAdd(byte src, byte dst)
        {
            int x = FlagX ? 1 : 0;
            int lo = (dst & 0x0F) + (src & 0x0F) + x;
            int hi = (dst & 0xF0) + (src & 0xF0);
            if (lo > 9) { lo += 6; }
            int res = hi + lo;
            if (res > 0x99) { res += 0x60; FlagC = true; FlagX = true; }
            else { FlagC = false; FlagX = false; }
            byte b = (byte)(res & 0xFF);
            if (b != 0) FlagZ = false;
            FlagN = (b & 0x80) != 0;
            return b;
        }

        private byte BcdSub(byte src, byte dst)
        {
            int x = FlagX ? 1 : 0;
            int lo = (dst & 0x0F) - (src & 0x0F) - x;
            int borrowLo = 0;
            if (lo < 0) { lo += 10; borrowLo = 1; }
            int hi = ((dst >> 4) & 0x0F) - ((src >> 4) & 0x0F) - borrowLo;
            if (hi < 0) { hi += 10; FlagC = true; FlagX = true; }
            else { FlagC = false; FlagX = false; }
            byte b = (byte)(((hi & 0x0F) << 4) | (lo & 0x0F));
            if (b != 0) FlagZ = false;
            FlagN = (b & 0x80) != 0;
            return b;
        }
    }
}
