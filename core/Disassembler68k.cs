using System;
using System.Collections.Generic;
using System.Text;

namespace Psmd.Core
{
    public class DisasmLine
    {
        public uint Address;
        public string HexBytes;
        public string Mnemonic;
        public int ByteLength;
    }

    public static class Disassembler68k
    {
        private static readonly string[] CcNames = new string[]
        {
            "T", "F", "HI", "LS", "CC", "CS", "NE", "EQ",
            "VC", "VS", "PL", "MI", "GE", "LT", "GT", "LE"
        };

        private static readonly string[] ShiftNames = new string[] { "AS", "LS", "ROX", "RO" };
        private static readonly string[] BitOpNames = new string[] { "BTST", "BCHG", "BCLR", "BSET" };

        public static List<DisasmLine> DisassembleRange(uint startAddr, int lineCount, IMemoryBus bus)
        {
            List<DisasmLine> list = new List<DisasmLine>(lineCount);
            uint addr = startAddr & 0x00FFFFFEu;
            for (int i = 0; i < lineCount; i++)
            {
                DisasmLine line = DisassembleOne(addr, bus);
                list.Add(line);
                addr = (addr + (uint)line.ByteLength) & 0x00FFFFFFu;
            }
            return list;
        }

        public static DisasmLine DisassembleOne(uint addr, IMemoryBus bus)
        {
            uint cur = addr & 0x00FFFFFEu;
            ushort op = bus.Read16(cur);
            cur += 2;

            string text = DecodeOpcode(op, addr, ref cur, bus);
            int len = (int)(cur - (addr & 0x00FFFFFEu));
            if (len < 2 || len > 12) len = 2;

            StringBuilder hex = new StringBuilder();
            for (int i = 0; i < len; i += 2)
            {
                if (i > 0) hex.Append(' ');
                hex.Append(bus.Read16((addr & 0x00FFFFFEu) + (uint)i).ToString("X4"));
            }

            DisasmLine line = new DisasmLine();
            line.Address = addr & 0x00FFFFFEu;
            line.HexBytes = hex.ToString();
            line.Mnemonic = text;
            line.ByteLength = len;
            return line;
        }

        private static string FormatEa(int mode, int reg, int size, ref uint cur, IMemoryBus bus)
        {
            switch (mode)
            {
                case 0: return "D" + reg;
                case 1: return "A" + reg;
                case 2: return "(A" + reg + ")";
                case 3: return "(A" + reg + ")+";
                case 4: return "-(A" + reg + ")";
                case 5:
                    {
                        short d16 = (short)bus.Read16(cur); cur += 2;
                        return string.Format("({0}$" + Math.Abs((int)d16).ToString("X") + ",A{1})", d16 < 0 ? "-" : "", reg);
                    }
                case 6:
                    {
                        ushort ext = bus.Read16(cur); cur += 2;
                        sbyte d8 = (sbyte)(ext & 0xFF);
                        string xReg = ((ext & 0x8000) != 0 ? "A" : "D") + ((ext >> 12) & 7);
                        string xSz = ((ext & 0x0800) != 0) ? ".L" : ".W";
                        return string.Format("({0}${1:X2},A{2},{3}{4})", d8 < 0 ? "-" : "", Math.Abs((int)d8), reg, xReg, xSz);
                    }
                default:
                    switch (reg)
                    {
                        case 0:
                            {
                                ushort w = bus.Read16(cur); cur += 2;
                                return string.Format("(${0:X4}).W", w);
                            }
                        case 1:
                            {
                                uint l = bus.Read32(cur); cur += 4;
                                return string.Format("(${0:X8}).L", l);
                            }
                        case 2:
                            {
                                uint basePc = cur;
                                short d16 = (short)bus.Read16(cur); cur += 2;
                                return string.Format("(${0:X6},PC)", (uint)(basePc + d16) & 0xFFFFFFu);
                            }
                        case 3:
                            {
                                uint basePc = cur;
                                ushort ext = bus.Read16(cur); cur += 2;
                                sbyte d8 = (sbyte)(ext & 0xFF);
                                string xReg = ((ext & 0x8000) != 0 ? "A" : "D") + ((ext >> 12) & 7);
                                return string.Format("(${0:X6},PC,{1})", (uint)(basePc + d8) & 0xFFFFFFu, xReg);
                            }
                        case 4:
                            {
                                if (size == 1) { byte b = (byte)bus.Read16(cur); cur += 2; return string.Format("#${0:X2}", b); }
                                if (size == 2) { ushort w = bus.Read16(cur); cur += 2; return string.Format("#${0:X4}", w); }
                                uint l = bus.Read32(cur); cur += 4; return string.Format("#${0:X8}", l);
                            }
                    }
                    return "?";
            }
        }

        private static string SizeSuffix(int sz)
        {
            if (sz == 1) return ".B";
            if (sz == 2) return ".W";
            return ".L";
        }

        private static string DecodeOpcode(ushort op, uint pcStart, ref uint cur, IMemoryBus bus)
        {
            int grp = (op >> 12) & 0x0F;

            if (grp == 1 || grp == 2 || grp == 3)
            {
                int sz = (grp == 1) ? 1 : (grp == 3) ? 2 : 4;
                int sm = (op >> 3) & 7; int sr = op & 7;
                int dr = (op >> 9) & 7; int dm = (op >> 6) & 7;
                string src = FormatEa(sm, sr, sz, ref cur, bus);
                string dst = FormatEa(dm, dr, sz, ref cur, bus);
                return string.Format("{0}{1} {2},{3}", (dm == 1) ? "MOVEA" : "MOVE", SizeSuffix(sz), src, dst);
            }

            if (grp == 6)
            {
                int cc = (op >> 8) & 15;
                string name = (cc == 0) ? "BRA" : (cc == 1) ? "BSR" : ("B" + CcNames[cc]);
                int disp = (sbyte)(op & 0xFF);
                string szStr = ".S";
                uint targetBase = pcStart + 2;
                if (disp == 0) { disp = (short)bus.Read16(cur); cur += 2; szStr = ".W"; }
                uint target = (uint)(targetBase + disp) & 0xFFFFFFu;
                return string.Format("{0}{1} ${2:X6}", name, szStr, target);
            }

            if (grp == 7)
            {
                int r = (op >> 9) & 7;
                int imm = (sbyte)(op & 0xFF);
                return string.Format("MOVEQ #${0:X2},D{1}", (byte)imm, r);
            }

            if (grp == 0)
            {
                if ((op & 0x0100) != 0)
                {
                    int m = (op >> 3) & 7; int r = op & 7;
                    int dReg = (op >> 9) & 7;
                    if (m == 1)
                    {
                        short d16 = (short)bus.Read16(cur); cur += 2;
                        return string.Format("MOVEP.{0} ...", ((op & 0x40) != 0) ? "L" : "W");
                    }
                    int bOp = (op >> 6) & 3;
                    string ea = FormatEa(m, r, (m == 0) ? 4 : 1, ref cur, bus);
                    return string.Format("{0} D{1},{2}", BitOpNames[bOp], dReg, ea);
                }
                int sub = (op >> 8) & 0x0F;
                if (sub == 8)
                {
                    int bOp = (op >> 6) & 3;
                    int bit = bus.Read16(cur) & 31; cur += 2;
                    string ea = FormatEa((op >> 3) & 7, op & 7, 1, ref cur, bus);
                    return string.Format("{0} #{1},{2}", BitOpNames[bOp], bit, ea);
                }
                int szc = (op >> 6) & 3;
                int sz = (szc == 0) ? 1 : (szc == 1) ? 2 : 4;
                string immName = (sub == 0) ? "ORI" : (sub == 2) ? "ANDI" : (sub == 4) ? "SUBI" : (sub == 6) ? "ADDI" : (sub == 10) ? "EORI" : (sub == 12) ? "CMPI" : null;
                if (immName != null)
                {
                    string immStr = (sz == 4) ? string.Format("#${0:X8}", bus.Read32(cur)) : string.Format("#${0:X4}", bus.Read16(cur));
                    cur += (uint)((sz == 4) ? 4 : 2);
                    int m = (op >> 3) & 7; int r = op & 7;
                    string eaStr = (m == 7 && r == 4) ? ((sz == 1) ? "CCR" : "SR") : FormatEa(m, r, sz, ref cur, bus);
                    return string.Format("{0}{1} {2},{3}", immName, SizeSuffix(sz), immStr, eaStr);
                }
            }

            if (grp == 4)
            {
                if (op == 0x4E70) return "RESET";
                if (op == 0x4E71) return "NOP";
                if (op == 0x4E72) { ushort v = bus.Read16(cur); cur += 2; return string.Format("STOP #${0:X4}", v); }
                if (op == 0x4E73) return "RTE";
                if (op == 0x4E75) return "RTS";
                if (op == 0x4E76) return "TRAPV";
                if (op == 0x4E77) return "RTR";
                if (op == 0x4AFC) return "ILLEGAL";
                if ((op & 0xFFF0) == 0x4E40) return string.Format("TRAP #{0}", op & 15);
                if ((op & 0xFFF8) == 0x4E50) { short d = (short)bus.Read16(cur); cur += 2; return string.Format("LINK A{0},#${1:X4}", op & 7, (ushort)d); }
                if ((op & 0xFFF8) == 0x4E58) return string.Format("UNLK A{0}", op & 7);
                if ((op & 0xFFF8) == 0x4840) return string.Format("SWAP D{0}", op & 7);

                int m = (op >> 3) & 7; int r = op & 7;
                if ((op & 0xFFC0) == 0x4E80) return "JSR " + FormatEa(m, r, 4, ref cur, bus);
                if ((op & 0xFFC0) == 0x4EC0) return "JMP " + FormatEa(m, r, 4, ref cur, bus);
                if ((op & 0xF1C0) == 0x41C0) return string.Format("LEA {0},A{1}", FormatEa(m, r, 4, ref cur, bus), (op >> 9) & 7);
                if ((op & 0xFB80) == 0x4880)
                {
                    if (m == 0 && (op & 0x0400) == 0) return string.Format("EXT.{0} D{1}", ((op & 0x40) != 0) ? "L" : "W", r);
                    ushort mask = bus.Read16(cur); cur += 2;
                    string ea = FormatEa(m, r, 2, ref cur, bus);
                    return string.Format("MOVEM.{0} #${1:X4},{2}", ((op & 0x40) != 0) ? "L" : "W", mask, ea);
                }
                if ((op & 0xFFC0) == 0x4840) return "PEA " + FormatEa(m, r, 4, ref cur, bus);

                int sub = (op >> 8) & 15;
                int szc = (op >> 6) & 3;
                if (szc == 3)
                {
                    if (sub == 0) return "MOVE SR," + FormatEa(m, r, 2, ref cur, bus);
                    if (sub == 4) return "MOVE " + FormatEa(m, r, 2, ref cur, bus) + ",CCR";
                    if (sub == 6) return "MOVE " + FormatEa(m, r, 2, ref cur, bus) + ",SR";
                    if (sub == 10) return "TAS " + FormatEa(m, r, 1, ref cur, bus);
                }
                else
                {
                    int sz = (szc == 0) ? 1 : (szc == 1) ? 2 : 4;
                    string name = (sub == 0) ? "NEGX" : (sub == 2) ? "CLR" : (sub == 4) ? "NEG" : (sub == 6) ? "NOT" : (sub == 10) ? "TST" : null;
                    if (name != null) return name + SizeSuffix(sz) + " " + FormatEa(m, r, sz, ref cur, bus);
                }
            }

            if (grp == 5)
            {
                int szc = (op >> 6) & 3;
                int m = (op >> 3) & 7; int r = op & 7;
                if (szc == 3)
                {
                    int cc = (op >> 8) & 15;
                    if (m == 1)
                    {
                        uint basePc = cur;
                        short d16 = (short)bus.Read16(cur); cur += 2;
                        return string.Format("DB{0} D{1},${2:X6}", CcNames[cc], r, (uint)(basePc + d16) & 0xFFFFFFu);
                    }
                    return string.Format("S{0} {1}", CcNames[cc], FormatEa(m, r, 1, ref cur, bus));
                }
                int sz = (szc == 0) ? 1 : (szc == 1) ? 2 : 4;
                int data = (op >> 9) & 7; if (data == 0) data = 8;
                string opName = ((op & 0x0100) != 0) ? "SUBQ" : "ADDQ";
                return string.Format("{0}{1} #{2},{3}", opName, SizeSuffix(sz), data, FormatEa(m, r, sz, ref cur, bus));
            }

            if (grp == 8 || grp == 9 || grp == 0xB || grp == 0xC || grp == 0xD)
            {
                int opmode = (op >> 6) & 7;
                int dReg = (op >> 9) & 7;
                int m = (op >> 3) & 7; int r = op & 7;
                string baseName = (grp == 8) ? "OR" : (grp == 9) ? "SUB" : (grp == 0xB) ? "CMP" : (grp == 0xC) ? "AND" : "ADD";

                if (opmode == 3 || opmode == 7)
                {
                    if (grp == 9 || grp == 0xB || grp == 0xD)
                    {
                        int sz = (opmode == 3) ? 2 : 4;
                        return string.Format("{0}A{1} {2},A{3}", baseName, SizeSuffix(sz), FormatEa(m, r, sz, ref cur, bus), dReg);
                    }
                    if (grp == 8) return string.Format("{0} {1},D{2}", (opmode == 3) ? "DIVU.W" : "DIVS.W", FormatEa(m, r, 2, ref cur, bus), dReg);
                    if (grp == 0xC) return string.Format("{0} {1},D{2}", (opmode == 3) ? "MULU.W" : "MULS.W", FormatEa(m, r, 2, ref cur, bus), dReg);
                }
                if (grp == 0xB && (op & 0x0100) != 0)
                {
                    int sz = (opmode == 4) ? 1 : (opmode == 5) ? 2 : 4;
                    if (m == 1) return string.Format("CMPM{0} (A{1})+,(A{2})+", SizeSuffix(sz), r, dReg);
                    return string.Format("EOR{0} D{1},{2}", SizeSuffix(sz), dReg, FormatEa(m, r, sz, ref cur, bus));
                }
                int size = ((opmode & 3) == 0) ? 1 : ((opmode & 3) == 1) ? 2 : 4;
                string ea = FormatEa(m, r, size, ref cur, bus);
                if ((opmode & 4) != 0)
                    return string.Format("{0}{1} D{2},{3}", baseName, SizeSuffix(size), dReg, ea);
                else
                    return string.Format("{0}{1} {2},D{3}", baseName, SizeSuffix(size), ea, dReg);
            }

            if (grp == 0xE)
            {
                int szc = (op >> 6) & 3;
                string dir = ((op & 0x0100) != 0) ? "L" : "R";
                if (szc == 3)
                {
                    int kind = (op >> 9) & 3;
                    return string.Format("{0}{1}.W {2}", ShiftNames[kind], dir, FormatEa((op >> 3) & 7, op & 7, 2, ref cur, bus));
                }
                int sz = (szc == 0) ? 1 : (szc == 1) ? 2 : 4;
                int kindR = (op >> 3) & 3;
                int cnt = (op >> 9) & 7;
                string cntStr = ((op & 0x20) != 0) ? ("D" + cnt) : ("#" + (cnt == 0 ? 8 : cnt));
                return string.Format("{0}{1}{2} {3},D{4}", ShiftNames[kindR], dir, SizeSuffix(sz), cntStr, op & 7);
            }

            return string.Format("DC.W ${0:X4}", op);
        }
    }
}
