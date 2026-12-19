using System;

namespace Psmd.Core
{
    public interface IZ80Bus
    {
        byte ReadZ80(ushort addr);
        void WriteZ80(ushort addr, byte val);
    }

    public class CpuZ80
    {
        // Flags: S Z Y H X P/V N C
        private const byte F_C = 0x01;
        private const byte F_N = 0x02;
        private const byte F_PV = 0x04;
        private const byte F_X = 0x08;
        private const byte F_H = 0x10;
        private const byte F_Y = 0x20;
        private const byte F_Z = 0x40;
        private const byte F_S = 0x80;

        public byte A, F, B, C, D, E, H, L;
        public byte A2, F2, B2, C2, D2, E2, H2, L2;
        public ushort IX, IY, SP, PC;
        public byte I, R;
        public bool IFF1, IFF2, Halted;
        public int IM;

        private readonly IZ80Bus _bus;
        private static readonly byte[] ParityTable = new byte[256];

        static CpuZ80()
        {
            for (int i = 0; i < 256; i++)
            {
                int bits = 0;
                int v = i;
                for (int b = 0; b < 8; b++) { bits += (v & 1); v >>= 1; }
                ParityTable[i] = ((bits & 1) == 0) ? F_PV : (byte)0;
            }
        }

        public CpuZ80(IZ80Bus bus)
        {
            _bus = bus;
            Reset();
        }

        public void Reset()
        {
            A = 0xFF; F = 0xFF; B = C = D = E = H = L = 0;
            A2 = F2 = B2 = C2 = D2 = E2 = H2 = L2 = 0;
            IX = IY = 0xFFFF;
            SP = 0xFFFF;
            PC = 0x0000;
            I = 0; R = 0;
            IFF1 = false; IFF2 = false; Halted = false; IM = 0;
        }

        public ushort AF { get { return (ushort)((A << 8) | F); } set { A = (byte)(value >> 8); F = (byte)value; } }
        public ushort BC { get { return (ushort)((B << 8) | C); } set { B = (byte)(value >> 8); C = (byte)value; } }
        public ushort DE { get { return (ushort)((D << 8) | E); } set { D = (byte)(value >> 8); E = (byte)value; } }
        public ushort HL { get { return (ushort)((H << 8) | L); } set { H = (byte)(value >> 8); L = (byte)value; } }

        private byte FetchByte() { byte v = _bus.ReadZ80(PC++); return v; }
        private ushort FetchWord() { byte lo = FetchByte(); byte hi = FetchByte(); return (ushort)(lo | (hi << 8)); }
        private void Push16(ushort v) { _bus.WriteZ80(--SP, (byte)(v >> 8)); _bus.WriteZ80(--SP, (byte)v); }
        private ushort Pop16() { byte lo = _bus.ReadZ80(SP++); byte hi = _bus.ReadZ80(SP++); return (ushort)(lo | (hi << 8)); }

        private byte ReadReg8(int r, ushort hlAddr, bool indexed, int disp)
        {
            switch (r)
            {
                case 0: return B;
                case 1: return C;
                case 2: return D;
                case 3: return E;
                case 4: return indexed ? (byte)(hlAddr >> 8) : H;
                case 5: return indexed ? (byte)hlAddr : L;
                case 6: return _bus.ReadZ80(indexed ? (ushort)(hlAddr + (sbyte)disp) : HL);
                default: return A;
            }
        }

        private void WriteReg8(int r, byte v, ushort hlAddr, bool indexed, int disp)
        {
            switch (r)
            {
                case 0: B = v; break;
                case 1: C = v; break;
                case 2: D = v; break;
                case 3: E = v; break;
                case 4: if (indexed) { /* IXH/IYH handled below */ } else H = v; break;
                case 5: if (indexed) { /* IXL/IYL handled below */ } else L = v; break;
                case 6: _bus.WriteZ80(indexed ? (ushort)(hlAddr + (sbyte)disp) : HL, v); break;
                default: A = v; break;
            }
        }

        public int TriggerInterrupt()
        {
            if (!IFF1) return 0;
            Halted = false;
            IFF1 = false;
            IFF2 = false;
            Push16(PC);
            if (IM == 2)
            {
                ushort vecAddr = (ushort)((I << 8) | 0xFF);
                byte lo = _bus.ReadZ80(vecAddr);
                byte hi = _bus.ReadZ80((ushort)(vecAddr + 1));
                PC = (ushort)(lo | (hi << 8));
                return 19;
            }
            PC = 0x0038;
            return 13;
        }

        public int Step()
        {
            if (Halted) return 4;
            R = (byte)((R & 0x80) | ((R + 1) & 0x7F));
            byte op = FetchByte();
            return ExecMain(op);
        }

        private int ExecMain(byte op)
        {
            // Prefix handling
            if (op == 0xCB) return ExecCB(false, 0);
            if (op == 0xED) return ExecED();
            if (op == 0xDD) return ExecIndexed(true);
            if (op == 0xFD) return ExecIndexed(false);

            // LD r, r' (0x40..0x7F excluding 0x76 HALT)
            if (op >= 0x40 && op <= 0x7F)
            {
                if (op == 0x76) { Halted = true; return 4; }
                int dst = (op >> 3) & 7;
                int src = op & 7;
                byte val = ReadReg8(src, HL, false, 0);
                WriteReg8(dst, val, HL, false, 0);
                return (dst == 6 || src == 6) ? 7 : 4;
            }

            // ALU A, r (0x80..0xBF)
            if (op >= 0x80 && op <= 0xBF)
            {
                int aluOp = (op >> 3) & 7;
                int src = op & 7;
                byte val = ReadReg8(src, HL, false, 0);
                ExecAlu(aluOp, val);
                return (src == 6) ? 7 : 4;
            }

            switch (op)
            {
                case 0x00: return 4; // NOP
                case 0x01: BC = FetchWord(); return 10;
                case 0x02: _bus.WriteZ80(BC, A); return 7;
                case 0x03: BC++; return 6;
                case 0x04: B = Inc8(B); return 4;
                case 0x05: B = Dec8(B); return 4;
                case 0x06: B = FetchByte(); return 7;
                case 0x07: { byte c = (byte)(A >> 7); A = (byte)((A << 1) | c); F = (byte)((F & (F_S | F_Z | F_PV)) | (A & (F_Y | F_X)) | c); return 4; } // RLCA
                case 0x08: { byte t = A; A = A2; A2 = t; t = F; F = F2; F2 = t; return 4; } // EX AF, AF'
                case 0x09: HL = Add16(HL, BC); return 11;
                case 0x0A: A = _bus.ReadZ80(BC); return 7;
                case 0x0B: BC--; return 6;
                case 0x0C: C = Inc8(C); return 4;
                case 0x0D: C = Dec8(C); return 4;
                case 0x0E: C = FetchByte(); return 7;
                case 0x0F: { byte c = (byte)(A & 1); A = (byte)((A >> 1) | (c << 7)); F = (byte)((F & (F_S | F_Z | F_PV)) | (A & (F_Y | F_X)) | c); return 4; } // RRCA

                case 0x10: { sbyte d = (sbyte)FetchByte(); B--; if (B != 0) { PC = (ushort)(PC + d); return 13; } return 8; } // DJNZ
                case 0x11: DE = FetchWord(); return 10;
                case 0x12: _bus.WriteZ80(DE, A); return 7;
                case 0x13: DE++; return 6;
                case 0x14: D = Inc8(D); return 4;
                case 0x15: D = Dec8(D); return 4;
                case 0x16: D = FetchByte(); return 7;
                case 0x17: { byte oldC = (byte)(F & 1); byte c = (byte)(A >> 7); A = (byte)((A << 1) | oldC); F = (byte)((F & (F_S | F_Z | F_PV)) | (A & (F_Y | F_X)) | c); return 4; } // RLA
                case 0x18: { sbyte d = (sbyte)FetchByte(); PC = (ushort)(PC + d); return 12; } // JR
                case 0x19: HL = Add16(HL, DE); return 11;
                case 0x1A: A = _bus.ReadZ80(DE); return 7;
                case 0x1B: DE--; return 6;
                case 0x1C: E = Inc8(E); return 4;
                case 0x1D: E = Dec8(E); return 4;
                case 0x1E: E = FetchByte(); return 7;
                case 0x1F: { byte oldC = (byte)(F & 1); byte c = (byte)(A & 1); A = (byte)((A >> 1) | (oldC << 7)); F = (byte)((F & (F_S | F_Z | F_PV)) | (A & (F_Y | F_X)) | c); return 4; } // RRA

                case 0x20: { sbyte d = (sbyte)FetchByte(); if ((F & F_Z) == 0) { PC = (ushort)(PC + d); return 12; } return 7; }
                case 0x21: HL = FetchWord(); return 10;
                case 0x22: { ushort a = FetchWord(); _bus.WriteZ80(a, L); _bus.WriteZ80((ushort)(a + 1), H); return 16; }
                case 0x23: HL++; return 6;
                case 0x24: H = Inc8(H); return 4;
                case 0x25: H = Dec8(H); return 4;
                case 0x26: H = FetchByte(); return 7;
                case 0x27: Daa(); return 4;
                case 0x28: { sbyte d = (sbyte)FetchByte(); if ((F & F_Z) != 0) { PC = (ushort)(PC + d); return 12; } return 7; }
                case 0x29: HL = Add16(HL, HL); return 11;
                case 0x2A: { ushort a = FetchWord(); L = _bus.ReadZ80(a); H = _bus.ReadZ80((ushort)(a + 1)); return 16; }
                case 0x2B: HL--; return 6;
                case 0x2C: L = Inc8(L); return 4;
                case 0x2D: L = Dec8(L); return 4;
                case 0x2E: L = FetchByte(); return 7;
                case 0x2F: A = (byte)~A; F = (byte)((F & (F_S | F_Z | F_PV | F_C)) | F_H | F_N | (A & (F_Y | F_X))); return 4; // CPL

                case 0x30: { sbyte d = (sbyte)FetchByte(); if ((F & F_C) == 0) { PC = (ushort)(PC + d); return 12; } return 7; }
                case 0x31: SP = FetchWord(); return 10;
                case 0x32: _bus.WriteZ80(FetchWord(), A); return 13;
                case 0x33: SP++; return 6;
                case 0x34: { ushort a = HL; _bus.WriteZ80(a, Inc8(_bus.ReadZ80(a))); return 11; }
                case 0x35: { ushort a = HL; _bus.WriteZ80(a, Dec8(_bus.ReadZ80(a))); return 11; }
                case 0x36: _bus.WriteZ80(HL, FetchByte()); return 10;
                case 0x37: F = (byte)((F & (F_S | F_Z | F_PV)) | (A & (F_Y | F_X)) | F_C); return 4; // SCF
                case 0x38: { sbyte d = (sbyte)FetchByte(); if ((F & F_C) != 0) { PC = (ushort)(PC + d); return 12; } return 7; }
                case 0x39: HL = Add16(HL, SP); return 11;
                case 0x3A: A = _bus.ReadZ80(FetchWord()); return 13;
                case 0x3B: SP--; return 6;
                case 0x3C: A = Inc8(A); return 4;
                case 0x3D: A = Dec8(A); return 4;
                case 0x3E: A = FetchByte(); return 7;
                case 0x3F: { byte c = (byte)(F & F_C); F = (byte)((F & (F_S | F_Z | F_PV)) | (A & (F_Y | F_X)) | (c != 0 ? F_H : F_C)); return 4; } // CCF

                case 0xC0: if (Cond(0)) { PC = Pop16(); return 11; } return 5;
                case 0xC1: BC = Pop16(); return 10;
                case 0xC2: { ushort a = FetchWord(); if (Cond(0)) PC = a; return 10; }
                case 0xC3: PC = FetchWord(); return 10;
                case 0xC4: { ushort a = FetchWord(); if (Cond(0)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xC5: Push16(BC); return 11;
                case 0xC6: ExecAlu(0, FetchByte()); return 7;
                case 0xC7: Push16(PC); PC = 0x00; return 11;
                case 0xC8: if (Cond(1)) { PC = Pop16(); return 11; } return 5;
                case 0xC9: PC = Pop16(); return 10;
                case 0xCA: { ushort a = FetchWord(); if (Cond(1)) PC = a; return 10; }
                case 0xCC: { ushort a = FetchWord(); if (Cond(1)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xCD: { ushort a = FetchWord(); Push16(PC); PC = a; return 17; }
                case 0xCE: ExecAlu(1, FetchByte()); return 7;
                case 0xCF: Push16(PC); PC = 0x08; return 11;

                case 0xD0: if (Cond(2)) { PC = Pop16(); return 11; } return 5;
                case 0xD1: DE = Pop16(); return 10;
                case 0xD2: { ushort a = FetchWord(); if (Cond(2)) PC = a; return 10; }
                case 0xD3: FetchByte(); return 11; // OUT (n), A (ignored in MD)
                case 0xD4: { ushort a = FetchWord(); if (Cond(2)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xD5: Push16(DE); return 11;
                case 0xD6: ExecAlu(2, FetchByte()); return 7;
                case 0xD7: Push16(PC); PC = 0x10; return 11;
                case 0xD8: if (Cond(3)) { PC = Pop16(); return 11; } return 5;
                case 0xD9: { byte t; t = B; B = B2; B2 = t; t = C; C = C2; C2 = t; t = D; D = D2; D2 = t; t = E; E = E2; E2 = t; t = H; H = H2; H2 = t; t = L; L = L2; L2 = t; return 4; } // EXX
                case 0xDA: { ushort a = FetchWord(); if (Cond(3)) PC = a; return 10; }
                case 0xDB: FetchByte(); A = 0xFF; return 11; // IN A, (n)
                case 0xDC: { ushort a = FetchWord(); if (Cond(3)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xDE: ExecAlu(3, FetchByte()); return 7;
                case 0xDF: Push16(PC); PC = 0x18; return 11;

                case 0xE0: if (Cond(4)) { PC = Pop16(); return 11; } return 5;
                case 0xE1: HL = Pop16(); return 10;
                case 0xE2: { ushort a = FetchWord(); if (Cond(4)) PC = a; return 10; }
                case 0xE3: { ushort t = Pop16(); Push16(HL); HL = t; return 19; } // EX (SP), HL
                case 0xE4: { ushort a = FetchWord(); if (Cond(4)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xE5: Push16(HL); return 11;
                case 0xE6: ExecAlu(4, FetchByte()); return 7;
                case 0xE7: Push16(PC); PC = 0x20; return 11;
                case 0xE8: if (Cond(5)) { PC = Pop16(); return 11; } return 5;
                case 0xE9: PC = HL; return 4;
                case 0xEA: { ushort a = FetchWord(); if (Cond(5)) PC = a; return 10; }
                case 0xEB: { ushort t = DE; DE = HL; HL = t; return 4; } // EX DE, HL
                case 0xEC: { ushort a = FetchWord(); if (Cond(5)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xEE: ExecAlu(5, FetchByte()); return 7;
                case 0xEF: Push16(PC); PC = 0x28; return 11;

                case 0xF0: if (Cond(6)) { PC = Pop16(); return 11; } return 5;
                case 0xF1: AF = Pop16(); return 10;
                case 0xF2: { ushort a = FetchWord(); if (Cond(6)) PC = a; return 10; }
                case 0xF3: IFF1 = false; IFF2 = false; return 4; // DI
                case 0xF4: { ushort a = FetchWord(); if (Cond(6)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xF5: Push16(AF); return 11;
                case 0xF6: ExecAlu(6, FetchByte()); return 7;
                case 0xF7: Push16(PC); PC = 0x30; return 11;
                case 0xF8: if (Cond(7)) { PC = Pop16(); return 11; } return 5;
                case 0xF9: SP = HL; return 6;
                case 0xFA: { ushort a = FetchWord(); if (Cond(7)) PC = a; return 10; }
                case 0xFB: IFF1 = true; IFF2 = true; return 4; // EI
                case 0xFC: { ushort a = FetchWord(); if (Cond(7)) { Push16(PC); PC = a; return 17; } return 10; }
                case 0xFE: ExecAlu(7, FetchByte()); return 7;
                case 0xFF: Push16(PC); PC = 0x38; return 11;
            }
            return 4;
        }

        private int ExecCB(bool indexed, ushort idxAddr)
        {
            byte op = FetchByte();
            int reg = op & 7;
            int bit = (op >> 3) & 7;
            int group = (op >> 6) & 3;

            byte val = indexed ? _bus.ReadZ80(idxAddr) : ReadReg8(reg, HL, false, 0);

            if (group == 0)
            {
                // Rotate/shift
                byte res = val;
                byte c = 0;
                switch (bit)
                {
                    case 0: c = (byte)(val >> 7); res = (byte)((val << 1) | c); break; // RLC
                    case 1: c = (byte)(val & 1); res = (byte)((val >> 1) | (c << 7)); break; // RRC
                    case 2: c = (byte)(val >> 7); res = (byte)((val << 1) | (F & 1)); break; // RL
                    case 3: c = (byte)(val & 1); res = (byte)((val >> 1) | ((F & 1) << 7)); break; // RR
                    case 4: c = (byte)(val >> 7); res = (byte)(val << 1); break; // SLA
                    case 5: c = (byte)(val & 1); res = (byte)((val >> 1) | (val & 0x80)); break; // SRA
                    case 6: c = (byte)(val >> 7); res = (byte)((val << 1) | 1); break; // SLL
                    case 7: c = (byte)(val & 1); res = (byte)(val >> 1); break; // SRL
                }
                F = (byte)((res & F_S) | (res == 0 ? F_Z : 0) | ParityTable[res] | c | (res & (F_Y | F_X)));
                if (indexed)
                {
                    _bus.WriteZ80(idxAddr, res);
                    if (reg != 6) WriteReg8(reg, res, HL, false, 0);
                    return 23;
                }
                WriteReg8(reg, res, HL, false, 0);
                return (reg == 6) ? 15 : 8;
            }
            else if (group == 1)
            {
                // BIT b, r
                bool zero = (val & (1 << bit)) == 0;
                byte newF = (byte)((F & F_C) | F_H);
                if (zero) newF |= (byte)(F_Z | F_PV);
                if (bit == 7 && !zero) newF |= F_S;
                newF |= (byte)(val & (F_Y | F_X));
                F = newF;
                return indexed ? 20 : ((reg == 6) ? 12 : 8);
            }
            else if (group == 2)
            {
                // RES b, r
                byte res = (byte)(val & ~(1 << bit));
                if (indexed)
                {
                    _bus.WriteZ80(idxAddr, res);
                    if (reg != 6) WriteReg8(reg, res, HL, false, 0);
                    return 23;
                }
                WriteReg8(reg, res, HL, false, 0);
                return (reg == 6) ? 15 : 8;
            }
            else
            {
                // SET b, r
                byte res = (byte)(val | (1 << bit));
                if (indexed)
                {
                    _bus.WriteZ80(idxAddr, res);
                    if (reg != 6) WriteReg8(reg, res, HL, false, 0);
                    return 23;
                }
                WriteReg8(reg, res, HL, false, 0);
                return (reg == 6) ? 15 : 8;
            }
        }

        private int ExecED()
        {
            byte op = FetchByte();
            switch (op)
            {
                case 0x42: HL = Sbc16(HL, BC); return 15;
                case 0x43: { ushort a = FetchWord(); _bus.WriteZ80(a, C); _bus.WriteZ80((ushort)(a + 1), B); return 20; }
                case 0x44: case 0x4C: case 0x54: case 0x5C: case 0x64: case 0x6C: case 0x74: case 0x7C:
                    { byte t = A; A = 0; ExecAlu(2, t); return 8; } // NEG
                case 0x45: case 0x4D: case 0x55: case 0x5D: case 0x65: case 0x6D: case 0x75: case 0x7D:
                    IFF1 = IFF2; PC = Pop16(); return 14; // RETN / RETI
                case 0x46: case 0x66: IM = 0; return 8;
                case 0x47: I = A; return 9;
                case 0x4A: HL = Adc16(HL, BC); return 15;
                case 0x4B: { ushort a = FetchWord(); C = _bus.ReadZ80(a); B = _bus.ReadZ80((ushort)(a + 1)); return 20; }
                case 0x4F: R = A; return 9;
                case 0x52: HL = Sbc16(HL, DE); return 15;
                case 0x53: { ushort a = FetchWord(); _bus.WriteZ80(a, E); _bus.WriteZ80((ushort)(a + 1), D); return 20; }
                case 0x56: case 0x76: IM = 1; return 8;
                case 0x57: A = I; F = (byte)((F & F_C) | (A & F_S) | (A == 0 ? F_Z : 0) | (IFF2 ? F_PV : 0)); return 9;
                case 0x5A: HL = Adc16(HL, DE); return 15;
                case 0x5B: { ushort a = FetchWord(); E = _bus.ReadZ80(a); D = _bus.ReadZ80((ushort)(a + 1)); return 20; }
                case 0x5E: case 0x7E: IM = 2; return 8;
                case 0x5F: A = R; F = (byte)((F & F_C) | (A & F_S) | (A == 0 ? F_Z : 0) | (IFF2 ? F_PV : 0)); return 9;
                case 0x62: HL = Sbc16(HL, HL); return 15;
                case 0x63: { ushort a = FetchWord(); _bus.WriteZ80(a, L); _bus.WriteZ80((ushort)(a + 1), H); return 20; }
                case 0x67: { byte m = _bus.ReadZ80(HL); byte lo = (byte)(A & 0x0F); A = (byte)((A & 0xF0) | (m & 0x0F)); _bus.WriteZ80(HL, (byte)((m >> 4) | (lo << 4))); F = (byte)((F & F_C) | (A & F_S) | (A == 0 ? F_Z : 0) | ParityTable[A]); return 18; } // RRD
                case 0x6A: HL = Adc16(HL, HL); return 15;
                case 0x6B: { ushort a = FetchWord(); L = _bus.ReadZ80(a); H = _bus.ReadZ80((ushort)(a + 1)); return 20; }
                case 0x6F: { byte m = _bus.ReadZ80(HL); byte lo = (byte)(A & 0x0F); A = (byte)((A & 0xF0) | (m >> 4)); _bus.WriteZ80(HL, (byte)((m << 4) | lo)); F = (byte)((F & F_C) | (A & F_S) | (A == 0 ? F_Z : 0) | ParityTable[A]); return 18; } // RLD
                case 0x72: HL = Sbc16(HL, SP); return 15;
                case 0x73: { ushort a = FetchWord(); _bus.WriteZ80(a, (byte)SP); _bus.WriteZ80((ushort)(a + 1), (byte)(SP >> 8)); return 20; }
                case 0x7A: HL = Adc16(HL, SP); return 15;
                case 0x7B: { ushort a = FetchWord(); byte lo = _bus.ReadZ80(a); byte hi = _bus.ReadZ80((ushort)(a + 1)); SP = (ushort)(lo | (hi << 8)); return 20; }

                case 0xA0: case 0xB0: // LDI / LDIR
                {
                    byte v = _bus.ReadZ80(HL); _bus.WriteZ80(DE, v);
                    HL++; DE++; BC--;
                    F = (byte)((F & (F_S | F_Z | F_C)) | (BC != 0 ? F_PV : 0));
                    if (op == 0xB0 && BC != 0) { PC -= 2; return 21; }
                    return 16;
                }
                case 0xA8: case 0xB8: // LDD / LDDR
                {
                    byte v = _bus.ReadZ80(HL); _bus.WriteZ80(DE, v);
                    HL--; DE--; BC--;
                    F = (byte)((F & (F_S | F_Z | F_C)) | (BC != 0 ? F_PV : 0));
                    if (op == 0xB8 && BC != 0) { PC -= 2; return 21; }
                    return 16;
                }
                case 0xA1: case 0xB1: // CPI / CPIR
                {
                    byte v = _bus.ReadZ80(HL); HL++; BC--;
                    int res = A - v;
                    F = (byte)((F & F_C) | F_N | ((res & 0x80) != 0 ? F_S : 0) | ((res & 0xFF) == 0 ? F_Z : 0) | (((A ^ v ^ res) & 0x10) != 0 ? F_H : 0) | (BC != 0 ? F_PV : 0));
                    if (op == 0xB1 && BC != 0 && (res & 0xFF) != 0) { PC -= 2; return 21; }
                    return 16;
                }
                case 0xA9: case 0xB9: // CPD / CPDR
                {
                    byte v = _bus.ReadZ80(HL); HL--; BC--;
                    int res = A - v;
                    F = (byte)((F & F_C) | F_N | ((res & 0x80) != 0 ? F_S : 0) | ((res & 0xFF) == 0 ? F_Z : 0) | (((A ^ v ^ res) & 0x10) != 0 ? F_H : 0) | (BC != 0 ? F_PV : 0));
                    if (op == 0xB9 && BC != 0 && (res & 0xFF) != 0) { PC -= 2; return 21; }
                    return 16;
                }
            }
            return 8;
        }

        private int ExecIndexed(bool isIx)
        {
            ushort idx = isIx ? IX : IY;
            byte op = FetchByte();

            if (op == 0xCB)
            {
                sbyte d = (sbyte)FetchByte();
                return ExecCB(true, (ushort)(idx + d));
            }
            if (op == 0xDD || op == 0xFD || op == 0xED)
            {
                return ExecMain(op);
            }

            // Handle IX/IY specific opcodes
            switch (op)
            {
                case 0x09: idx = Add16(idx, BC); if (isIx) IX = idx; else IY = idx; return 15;
                case 0x19: idx = Add16(idx, DE); if (isIx) IX = idx; else IY = idx; return 15;
                case 0x21: idx = FetchWord(); if (isIx) IX = idx; else IY = idx; return 14;
                case 0x22: { ushort a = FetchWord(); _bus.WriteZ80(a, (byte)idx); _bus.WriteZ80((ushort)(a + 1), (byte)(idx >> 8)); return 20; }
                case 0x23: idx++; if (isIx) IX = idx; else IY = idx; return 10;
                case 0x24: { byte hi = Inc8((byte)(idx >> 8)); idx = (ushort)((hi << 8) | (idx & 0xFF)); if (isIx) IX = idx; else IY = idx; return 8; }
                case 0x25: { byte hi = Dec8((byte)(idx >> 8)); idx = (ushort)((hi << 8) | (idx & 0xFF)); if (isIx) IX = idx; else IY = idx; return 8; }
                case 0x26: { byte hi = FetchByte(); idx = (ushort)((hi << 8) | (idx & 0xFF)); if (isIx) IX = idx; else IY = idx; return 11; }
                case 0x29: idx = Add16(idx, idx); if (isIx) IX = idx; else IY = idx; return 15;
                case 0x2A: { ushort a = FetchWord(); idx = (ushort)(_bus.ReadZ80(a) | (_bus.ReadZ80((ushort)(a + 1)) << 8)); if (isIx) IX = idx; else IY = idx; return 20; }
                case 0x2B: idx--; if (isIx) IX = idx; else IY = idx; return 10;
                case 0x2C: { byte lo = Inc8((byte)idx); idx = (ushort)((idx & 0xFF00) | lo); if (isIx) IX = idx; else IY = idx; return 8; }
                case 0x2D: { byte lo = Dec8((byte)idx); idx = (ushort)((idx & 0xFF00) | lo); if (isIx) IX = idx; else IY = idx; return 8; }
                case 0x2E: { byte lo = FetchByte(); idx = (ushort)((idx & 0xFF00) | lo); if (isIx) IX = idx; else IY = idx; return 11; }
                case 0x34: { sbyte d = (sbyte)FetchByte(); ushort a = (ushort)(idx + d); _bus.WriteZ80(a, Inc8(_bus.ReadZ80(a))); return 23; }
                case 0x35: { sbyte d = (sbyte)FetchByte(); ushort a = (ushort)(idx + d); _bus.WriteZ80(a, Dec8(_bus.ReadZ80(a))); return 23; }
                case 0x36: { sbyte d = (sbyte)FetchByte(); byte v = FetchByte(); _bus.WriteZ80((ushort)(idx + d), v); return 19; }
                case 0x39: idx = Add16(idx, SP); if (isIx) IX = idx; else IY = idx; return 15;
                case 0xE1: idx = Pop16(); if (isIx) IX = idx; else IY = idx; return 14;
                case 0xE3: { ushort t = Pop16(); Push16(idx); idx = t; if (isIx) IX = idx; else IY = idx; return 23; }
                case 0xE5: Push16(idx); return 15;
                case 0xE9: PC = idx; return 8;
                case 0xF9: SP = idx; return 10;
            }

            // LD r, (IX+d) / LD (IX+d), r / ALU (IX+d)
            if (op >= 0x40 && op <= 0x7F && op != 0x76)
            {
                int dst = (op >> 3) & 7;
                int src = op & 7;
                if (dst == 6 || src == 6)
                {
                    sbyte d = (sbyte)FetchByte();
                    ushort a = (ushort)(idx + d);
                    if (src == 6)
                    {
                        byte v = _bus.ReadZ80(a);
                        WriteReg8(dst, v, HL, false, 0);
                    }
                    else
                    {
                        byte v = ReadReg8(src, HL, false, 0);
                        _bus.WriteZ80(a, v);
                    }
                    return 19;
                }
                // IXH/IXL undocumented 8-bit ops
                byte sv = ReadIdxReg(src, idx);
                WriteIdxReg(dst, sv, ref idx);
                if (isIx) IX = idx; else IY = idx;
                return 8;
            }

            if (op >= 0x80 && op <= 0xBF)
            {
                int aluOp = (op >> 3) & 7;
                int src = op & 7;
                if (src == 6)
                {
                    sbyte d = (sbyte)FetchByte();
                    ExecAlu(aluOp, _bus.ReadZ80((ushort)(idx + d)));
                    return 19;
                }
                ExecAlu(aluOp, ReadIdxReg(src, idx));
                return 8;
            }

            return ExecMain(op);
        }

        private byte ReadIdxReg(int r, ushort idx)
        {
            if (r == 4) return (byte)(idx >> 8);
            if (r == 5) return (byte)idx;
            return ReadReg8(r, HL, false, 0);
        }

        private void WriteIdxReg(int r, byte v, ref ushort idx)
        {
            if (r == 4) idx = (ushort)((v << 8) | (idx & 0xFF));
            else if (r == 5) idx = (ushort)((idx & 0xFF00) | v);
            else WriteReg8(r, v, HL, false, 0);
        }

        private bool Cond(int cc)
        {
            switch (cc)
            {
                case 0: return (F & F_Z) == 0;
                case 1: return (F & F_Z) != 0;
                case 2: return (F & F_C) == 0;
                case 3: return (F & F_C) != 0;
                case 4: return (F & F_PV) == 0;
                case 5: return (F & F_PV) != 0;
                case 6: return (F & F_S) == 0;
                default: return (F & F_S) != 0;
            }
        }

        private byte Inc8(byte v)
        {
            byte res = (byte)(v + 1);
            F = (byte)((F & F_C) | (res & F_S) | (res == 0 ? F_Z : 0) | ((v & 0x0F) == 0x0F ? F_H : 0) | (v == 0x7F ? F_PV : 0) | (res & (F_Y | F_X)));
            return res;
        }

        private byte Dec8(byte v)
        {
            byte res = (byte)(v - 1);
            F = (byte)((F & F_C) | F_N | (res & F_S) | (res == 0 ? F_Z : 0) | ((v & 0x0F) == 0x00 ? F_H : 0) | (v == 0x80 ? F_PV : 0) | (res & (F_Y | F_X)));
            return res;
        }

        private ushort Add16(ushort a, ushort b)
        {
            int sum = a + b;
            ushort res = (ushort)sum;
            F = (byte)((F & (F_S | F_Z | F_PV)) | (((a ^ b ^ sum) & 0x1000) != 0 ? F_H : 0) | ((sum > 0xFFFF) ? F_C : 0) | ((res >> 8) & (F_Y | F_X)));
            return res;
        }

        private ushort Adc16(ushort a, ushort b)
        {
            int cy = F & 1;
            int sum = a + b + cy;
            ushort res = (ushort)sum;
            bool ovf = (((a ^ b) & 0x8000) == 0) && (((a ^ res) & 0x8000) != 0);
            F = (byte)(((res & 0x8000) != 0 ? F_S : 0) | (res == 0 ? F_Z : 0) | (((a ^ b ^ sum) & 0x1000) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | ((sum > 0xFFFF) ? F_C : 0));
            return res;
        }

        private ushort Sbc16(ushort a, ushort b)
        {
            int cy = F & 1;
            int diff = a - b - cy;
            ushort res = (ushort)diff;
            bool ovf = (((a ^ b) & 0x8000) != 0) && (((a ^ res) & 0x8000) != 0);
            F = (byte)(F_N | ((res & 0x8000) != 0 ? F_S : 0) | (res == 0 ? F_Z : 0) | (((a ^ b ^ diff) & 0x1000) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | (diff < 0 ? F_C : 0));
            return res;
        }

        private void ExecAlu(int op, byte v)
        {
            switch (op)
            {
                case 0: // ADD
                    {
                        int s = A + v;
                        byte r = (byte)s;
                        bool ovf = (((A ^ v) & 0x80) == 0) && (((A ^ r) & 0x80) != 0);
                        F = (byte)((r & F_S) | (r == 0 ? F_Z : 0) | (((A ^ v ^ s) & 0x10) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | (s > 0xFF ? F_C : 0) | (r & (F_Y | F_X)));
                        A = r;
                        break;
                    }
                case 1: // ADC
                    {
                        int cy = F & 1;
                        int s = A + v + cy;
                        byte r = (byte)s;
                        bool ovf = (((A ^ v) & 0x80) == 0) && (((A ^ r) & 0x80) != 0);
                        F = (byte)((r & F_S) | (r == 0 ? F_Z : 0) | (((A ^ v ^ s) & 0x10) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | (s > 0xFF ? F_C : 0) | (r & (F_Y | F_X)));
                        A = r;
                        break;
                    }
                case 2: // SUB
                    {
                        int s = A - v;
                        byte r = (byte)s;
                        bool ovf = (((A ^ v) & 0x80) != 0) && (((A ^ r) & 0x80) != 0);
                        F = (byte)(F_N | (r & F_S) | (r == 0 ? F_Z : 0) | (((A ^ v ^ s) & 0x10) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | (s < 0 ? F_C : 0) | (r & (F_Y | F_X)));
                        A = r;
                        break;
                    }
                case 3: // SBC
                    {
                        int cy = F & 1;
                        int s = A - v - cy;
                        byte r = (byte)s;
                        bool ovf = (((A ^ v) & 0x80) != 0) && (((A ^ r) & 0x80) != 0);
                        F = (byte)(F_N | (r & F_S) | (r == 0 ? F_Z : 0) | (((A ^ v ^ s) & 0x10) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | (s < 0 ? F_C : 0) | (r & (F_Y | F_X)));
                        A = r;
                        break;
                    }
                case 4: // AND
                    A &= v;
                    F = (byte)((A & F_S) | (A == 0 ? F_Z : 0) | F_H | ParityTable[A] | (A & (F_Y | F_X)));
                    break;
                case 5: // XOR
                    A ^= v;
                    F = (byte)((A & F_S) | (A == 0 ? F_Z : 0) | ParityTable[A] | (A & (F_Y | F_X)));
                    break;
                case 6: // OR
                    A |= v;
                    F = (byte)((A & F_S) | (A == 0 ? F_Z : 0) | ParityTable[A] | (A & (F_Y | F_X)));
                    break;
                case 7: // CP
                    {
                        int s = A - v;
                        byte r = (byte)s;
                        bool ovf = (((A ^ v) & 0x80) != 0) && (((A ^ r) & 0x80) != 0);
                        F = (byte)(F_N | (r & F_S) | (r == 0 ? F_Z : 0) | (((A ^ v ^ s) & 0x10) != 0 ? F_H : 0) | (ovf ? F_PV : 0) | (s < 0 ? F_C : 0) | (v & (F_Y | F_X)));
                        break;
                    }
            }
        }

        private void Daa()
        {
            byte corr = 0;
            byte cy = (byte)(F & F_C);
            if (((F & F_H) != 0) || ((A & 0x0F) > 9)) corr |= 0x06;
            if ((cy != 0) || (A > 0x99)) { corr |= 0x60; cy = F_C; }
            int res = ((F & F_N) != 0) ? (A - corr) : (A + corr);
            byte r = (byte)res;
            byte h = (byte)(((A ^ r) & 0x10) != 0 ? F_H : 0);
            A = r;
            F = (byte)((F & F_N) | (A & F_S) | (A == 0 ? F_Z : 0) | h | ParityTable[A] | cy | (A & (F_Y | F_X)));
        }
    }
}
