using System;

namespace Psmd.Core
{
    public interface IMemoryBus
    {
        byte Read8(uint addr);
        ushort Read16(uint addr);
        uint Read32(uint addr);
        void Write8(uint addr, byte val);
        void Write16(uint addr, ushort val);
        void Write32(uint addr, uint val);
    }

    [Flags]
    public enum PadButtons
    {
        None  = 0,
        Up    = 1 << 0,
        Down  = 1 << 1,
        Left  = 1 << 2,
        Right = 1 << 3,
        B     = 1 << 4,
        C     = 1 << 5,
        A     = 1 << 6,
        Start = 1 << 7,
        Z     = 1 << 8,
        Y     = 1 << 9,
        X     = 1 << 10,
        Mode  = 1 << 11
    }

    public class JoypadState
    {
        public PadButtons Buttons = PadButtons.None;
        public bool SixButtonMode = false;
        private byte _dataOut = 0x40;
        private byte _ctrl = 0x00;
        private int _thCounter = 0;
        private int _resetTimeout = 0;

        public void Reset()
        {
            _dataOut = 0x40;
            _ctrl = 0x00;
            _thCounter = 0;
            _resetTimeout = 0;
        }

        public void TickFrame()
        {
            if (_resetTimeout > 0)
            {
                _resetTimeout--;
                if (_resetTimeout == 0) _thCounter = 0;
            }
        }

        public byte ReadCtrl() { return _ctrl; }
        public void WriteCtrl(byte val) { _ctrl = val; }

        public void WriteData(byte val)
        {
            bool oldTh = (_dataOut & 0x40) != 0;
            bool newTh = (val & 0x40) != 0;
            _dataOut = val;
            if (!oldTh && newTh)
            {
                _thCounter = (_thCounter + 1) & 3;
                _resetTimeout = 3;
            }
        }

        public byte ReadData()
        {
            bool thHigh = (_ctrl & 0x40) == 0 || (_dataOut & 0x40) != 0;
            int res = 0x3F;

            if (thHigh)
            {
                if ((Buttons & PadButtons.Up) != 0) res &= ~0x01;
                if ((Buttons & PadButtons.Down) != 0) res &= ~0x02;
                if ((Buttons & PadButtons.Left) != 0) res &= ~0x04;
                if ((Buttons & PadButtons.Right) != 0) res &= ~0x08;
                if ((Buttons & PadButtons.B) != 0) res &= ~0x10;
                if ((Buttons & PadButtons.C) != 0) res &= ~0x20;

                if (SixButtonMode && _thCounter == 3)
                {
                    res = 0x3F;
                    if ((Buttons & PadButtons.Z) != 0) res &= ~0x01;
                    if ((Buttons & PadButtons.Y) != 0) res &= ~0x02;
                    if ((Buttons & PadButtons.X) != 0) res &= ~0x04;
                    if ((Buttons & PadButtons.Mode) != 0) res &= ~0x08;
                    if ((Buttons & PadButtons.B) != 0) res &= ~0x10;
                    if ((Buttons & PadButtons.C) != 0) res &= ~0x20;
                }
            }
            else
            {
                if ((Buttons & PadButtons.Up) != 0) res &= ~0x01;
                if ((Buttons & PadButtons.Down) != 0) res &= ~0x02;
                res &= ~0x0C; // Bits 2,3 = 0 indicates pad present
                if ((Buttons & PadButtons.A) != 0) res &= ~0x10;
                if ((Buttons & PadButtons.Start) != 0) res &= ~0x20;

                if (SixButtonMode && _thCounter == 2)
                {
                    res &= ~0x0F; // Bits 0..3 = 0 identifies 6-button pad!
                }
                else if (SixButtonMode && _thCounter == 3)
                {
                    res |= 0x0F;
                }
            }

            if (thHigh) res |= 0x40;
            return (byte)res;
        }
    }

    public class Bus : IMemoryBus, IZ80Bus
    {
        public byte[] Rom = new byte[0];
        public readonly byte[] Ram68k = new byte[65536];
        public readonly byte[] Z80Ram = new byte[8192];
        public readonly byte[] Sram = new byte[65536];

        public readonly Vdp Vdp;
        public readonly Ym2612 Ym;
        public readonly Sn76489 Psg;
        public readonly Svp Svp = new Svp();
        public CpuZ80 Z80;

        public readonly JoypadState Pad1 = new JoypadState();
        public readonly JoypadState Pad2 = new JoypadState();
        private byte _expData = 0x7F;
        private byte _expCtrl = 0x00;

        public bool IsPal = false;
        public bool IsJapanese = false;

        // Z80 Bus control
        public bool Z80BusRequested = false;
        public bool Z80ResetHeld = true;
        private uint _z80BankReg = 0; // 9-bit bank address bits 23..15
        private int _z80BankShiftPos = 0;

        // SRAM / SSF2 banking
        public bool SramMapped = false;
        private bool _sramEnabled = true;
        private bool _sramWriteProtect = false;
        private uint _sramStart = 0x200000;
        private uint _sramEnd = 0x20FFFF;
        private readonly byte[] _ssf2Banks = new byte[] { 0, 1, 2, 3, 4, 5, 6, 7 };

        public Bus(Vdp vdp, Ym2612 ym, Sn76489 psg)
        {
            Vdp = vdp;
            Ym = ym;
            Psg = psg;
            Vdp.DmaReadWord = Read16;
        }

        public void LoadRom(byte[] romData, RomInfo info)
        {
            Rom = romData ?? new byte[0];
            Array.Clear(Sram, 0, Sram.Length);
            bool isSvp = false;
            if (info != null)
            {
                string ov = (info.OverseasTitle ?? "").ToUpperInvariant();
                string dm = (info.DomesticTitle ?? "").ToUpperInvariant();
                string sn = (info.SerialNumber ?? "").ToUpperInvariant();
                if (ov.Contains("VIRTUA RACING") || dm.Contains("VIRTUA RACING") || sn.Contains("1229") || sn.Contains("7001"))
                {
                    isSvp = (Rom.Length >= 0x20000);
                }
            }
            if (info != null && info.HasSram && !isSvp)
            {
                SramMapped = true;
                _sramStart = info.SramStart & 0xFFFFFFu;
                _sramEnd = info.SramEnd & 0xFFFFFFu;
                _sramEnabled = true;
            }
            else
            {
                SramMapped = false;
                _sramEnabled = false;
            }
            Svp.LoadRom(Rom, isSvp);
            Vdp.SvpActive = Svp.Active;
            Reset();
        }

        public void Reset()
        {
            Array.Clear(Ram68k, 0, Ram68k.Length);
            Array.Clear(Z80Ram, 0, Z80Ram.Length);
            Pad1.Reset();
            Pad2.Reset();
            _expData = 0x7F;
            _expCtrl = 0x00;
            Z80BusRequested = false;
            Z80ResetHeld = true;
            _z80BankReg = 0;
            _z80BankShiftPos = 0;
            for (int i = 0; i < 8; i++) _ssf2Banks[i] = (byte)i;
            Svp.Reset();
            if (Z80 != null) Z80.Reset();
        }

        private int MapRomOffset(uint addr)
        {
            if (Rom.Length == 0) return -1;
            if (Rom.Length > 0x400000)
            {
                int bankIdx = (int)((addr >> 19) & 7);
                uint mapped = ((uint)_ssf2Banks[bankIdx] << 19) | (addr & 0x7FFFFu);
                if (mapped < (uint)Rom.Length) return (int)mapped;
            }
            if (addr < (uint)Rom.Length) return (int)addr;
            return (int)(addr % (uint)Rom.Length);
        }

        public byte Read8(uint addr)
        {
            addr &= 0x00FFFFFFu;

            // Cartridge ROM / SVP DRAM / SRAM
            if (addr < 0x400000u)
            {
                if (Svp.Active)
                {
                    if (addr >= 0x300000u && addr <= 0x37FFFFu) return Svp.ReadDram8(addr);
                    if (addr >= 0x390000u && addr <= 0x39FFFFu) return Svp.ReadCell8(addr, false);
                    if (addr >= 0x3A0000u && addr <= 0x3AFFFFu) return Svp.ReadCell8(addr, true);
                }
                if (SramMapped && _sramEnabled && addr >= _sramStart && addr <= _sramEnd)
                {
                    return Sram[(addr - _sramStart) & 0xFFFFu];
                }
                int off = MapRomOffset(addr);
                return (off >= 0) ? Rom[off] : (byte)0xFF;
            }

            if (Svp.Active && addr >= 0xA15000u && addr <= 0xA150FFu)
            {
                return Svp.ReadReg8(addr);
            }

            // Z80 address space (68K access)
            if (addr >= 0xA00000u && addr <= 0xA0FFFFu)
            {
                if (Z80BusRequested || Z80ResetHeld)
                {
                    ushort zAddr = (ushort)(addr & 0xFFFFu);
                    if (zAddr < 0x4000) return Z80Ram[zAddr & 0x1FFF];
                    if (zAddr >= 0x4000 && zAddr <= 0x5FFF) return Ym.ReadStatus();
                }
                return 0xFF;
            }

            // I/O & Control
            if (addr >= 0xA10000u && addr <= 0xA1001Fu)
            {
                uint reg = addr & 0x1Eu;
                if (reg == 0x00)
                {
                    byte ver = (byte)((IsJapanese ? 0x00 : 0x80) | (IsPal ? 0x40 : 0x00) | 0x20);
                    return ver;
                }
                if (reg == 0x02) return Pad1.ReadData();
                if (reg == 0x04) return Pad2.ReadData();
                if (reg == 0x06) return _expData;
                if (reg == 0x08) return Pad1.ReadCtrl();
                if (reg == 0x0A) return Pad2.ReadCtrl();
                if (reg == 0x0C) return _expCtrl;
                return 0xFF;
            }

            // Z80 BusReq status
            if (addr == 0xA11100u || addr == 0xA11101u)
            {
                if ((addr & 1) == 0)
                {
                    return Z80BusRequested ? (byte)0x00 : (byte)0x01;
                }
                return 0xFF;
            }

            if (addr == 0xA11200u || addr == 0xA11201u)
            {
                return Z80ResetHeld ? (byte)0x00 : (byte)0x01;
            }

            // VDP
            if ((addr & 0xE700E0u) == 0xC00000u)
            {
                uint port = addr & 0x1Fu;
                if (port < 4)
                {
                    ushort w = Vdp.ReadData16();
                    return ((addr & 1) == 0) ? (byte)(w >> 8) : (byte)(w & 0xFF);
                }
                if (port < 8)
                {
                    ushort w = Vdp.ReadControl16();
                    return ((addr & 1) == 0) ? (byte)(w >> 8) : (byte)(w & 0xFF);
                }
                if (port < 16)
                {
                    ushort w = Vdp.ReadHVCounter();
                    return ((addr & 1) == 0) ? (byte)(w >> 8) : (byte)(w & 0xFF);
                }
                return 0xFF;
            }

            // 68K Work RAM
            if (addr >= 0xE00000u)
            {
                return Ram68k[addr & 0xFFFFu];
            }

            return 0xFF;
        }

        public ushort Read16(uint addr)
        {
            addr &= 0x00FFFFFEu;

            if (addr < 0x400000u)
            {
                if (Svp.Active)
                {
                    if (addr >= 0x300000u && addr <= 0x37FFFFu) return Svp.ReadDram16(addr);
                    if (addr >= 0x390000u && addr <= 0x39FFFFu) return Svp.ReadCell1_16(addr);
                    if (addr >= 0x3A0000u && addr <= 0x3AFFFFu) return Svp.ReadCell2_16(addr);
                }
                if (SramMapped && _sramEnabled && addr >= _sramStart && addr <= _sramEnd)
                {
                    uint offS = (addr - _sramStart) & 0xFFFEu;
                    return (ushort)((Sram[offS] << 8) | Sram[offS + 1]);
                }
                int off = MapRomOffset(addr);
                if (off >= 0 && off + 1 < Rom.Length)
                    return (ushort)((Rom[off] << 8) | Rom[off + 1]);
                return 0xFFFF;
            }

            if (Svp.Active && addr >= 0xA15000u && addr <= 0xA150FFu)
            {
                return Svp.ReadReg16(addr);
            }

            if ((addr & 0xE700E0u) == 0xC00000u)
            {
                uint port = addr & 0x1Fu;
                if (port < 4) return Vdp.ReadData16();
                if (port < 8) return Vdp.ReadControl16();
                if (port < 16) return Vdp.ReadHVCounter();
                return 0xFFFF;
            }

            if (addr >= 0xE00000u)
            {
                uint a = addr & 0xFFFFu;
                return (ushort)((Ram68k[a] << 8) | Ram68k[a + 1]);
            }

            return (ushort)((Read8(addr) << 8) | Read8(addr + 1));
        }

        public uint Read32(uint addr)
        {
            return ((uint)Read16(addr) << 16) | Read16(addr + 2);
        }

        public void Write8(uint addr, byte val)
        {
            addr &= 0x00FFFFFFu;

            // SVP DRAM / SRAM / Mapper
            if (addr < 0x400000u)
            {
                if (Svp.Active && addr >= 0x300000u && addr <= 0x37FFFFu)
                {
                    Svp.WriteDram8(addr, val);
                    return;
                }
                if (SramMapped && _sramEnabled && !_sramWriteProtect && addr >= _sramStart && addr <= _sramEnd)
                {
                    Sram[(addr - _sramStart) & 0xFFFFu] = val;
                }
                return;
            }

            if (Svp.Active && addr >= 0xA15000u && addr <= 0xA150FFu)
            {
                return;
            }

            if (addr == 0xA130F1u)
            {
                _sramEnabled = (val & 0x01) != 0;
                _sramWriteProtect = (val & 0x02) != 0;
                return;
            }
            if (addr >= 0xA130F3u && addr <= 0xA130FFu && (addr & 1) == 1)
            {
                int slot = (int)((addr - 0xA130F1u) >> 1);
                if (slot >= 1 && slot < 8) _ssf2Banks[slot] = val;
                return;
            }

            // Z80 space
            if (addr >= 0xA00000u && addr <= 0xA0FFFFu)
            {
                if (Z80BusRequested || Z80ResetHeld)
                {
                    ushort zAddr = (ushort)(addr & 0xFFFFu);
                    if (zAddr < 0x4000) Z80Ram[zAddr & 0x1FFF] = val;
                    else if (zAddr >= 0x4000 && zAddr <= 0x5FFF) Ym.WritePort(zAddr & 3, val);
                    else if (zAddr >= 0x6000 && zAddr <= 0x60FF) WriteZ80BankBit(val);
                    else if ((zAddr & 0xFFF9) == 0x7F11) Psg.Write(val);
                }
                return;
            }

            // I/O
            if (addr >= 0xA10000u && addr <= 0xA1001Fu)
            {
                uint reg = addr & 0x1Eu;
                if (reg == 0x02) Pad1.WriteData(val);
                else if (reg == 0x04) Pad2.WriteData(val);
                else if (reg == 0x06) _expData = val;
                else if (reg == 0x08) Pad1.WriteCtrl(val);
                else if (reg == 0x0A) Pad2.WriteCtrl(val);
                else if (reg == 0x0C) _expCtrl = val;
                return;
            }

            // Z80 BusReq
            if (addr >= 0xA00000u && addr <= 0xA0FFFFu)
            {
                ushort zAddr = (ushort)(addr & 0xFFFFu);
                if (zAddr < 0x4000)
                {
                    Write8(addr, (byte)(val >> 8));
                    Write8(addr + 1, (byte)(val & 0xFF));
                }
                else
                {
                    // Word writes to Z80 I/O ports (YM2612/Bank/PSG) pass upper byte on hardware
                    Write8(addr, (byte)(val >> 8));
                }
                return;
            }

            if (addr == 0xA11100u)
            {
                Z80BusRequested = (val & 0x01) != 0;
                return;
            }
            if (addr == 0xA11200u)
            {
                bool release = (val & 0x01) != 0;
                if (!release && !Z80ResetHeld) Ym.Reset();
                if (Z80ResetHeld && release && Z80 != null) Z80.Reset();
                Z80ResetHeld = !release;
                return;
            }

            // VDP / PSG
            if ((addr & 0xE700E0u) == 0xC00000u)
            {
                uint port = addr & 0x1Fu;
                if (port < 4)
                {
                    Vdp.WriteData16((ushort)((val << 8) | val));
                }
                else if (port < 8)
                {
                    Vdp.WriteControl16((ushort)((val << 8) | val));
                }
                else if (port == 0x11 || port == 0x13 || port == 0x15 || port == 0x17)
                {
                    Psg.Write(val);
                }
                return;
            }

            // Work RAM
            if (addr >= 0xE00000u)
            {
                Ram68k[addr & 0xFFFFu] = val;
            }
        }

        public void Write16(uint addr, ushort val)
        {
            addr &= 0x00FFFFFEu;

            if (addr < 0x400000u)
            {
                if (Svp.Active && addr >= 0x300000u && addr <= 0x37FFFFu)
                {
                    Svp.WriteDram16(addr, val);
                    return;
                }
                if (SramMapped && _sramEnabled && !_sramWriteProtect && addr >= _sramStart && addr <= _sramEnd)
                {
                    uint offS = (addr - _sramStart) & 0xFFFEu;
                    Sram[offS] = (byte)(val >> 8);
                    Sram[offS + 1] = (byte)(val & 0xFF);
                }
                return;
            }

            if (Svp.Active && addr >= 0xA15000u && addr <= 0xA150FFu)
            {
                Svp.WriteReg16(addr, val);
                return;
            }

            if (addr >= 0xA00000u && addr <= 0xA0FFFFu)
            {
                ushort zAddr = (ushort)(addr & 0xFFFFu);
                if (zAddr < 0x4000)
                {
                    Write8(addr, (byte)(val >> 8));
                    Write8(addr + 1, (byte)(val & 0xFF));
                }
                else
                {
                    // Word writes to Z80 I/O ports (YM2612/Bank/PSG) pass upper byte on hardware
                    Write8(addr, (byte)(val >> 8));
                }
                return;
            }

            if (addr == 0xA11100u)
            {
                Z80BusRequested = (val & 0x0100) != 0;
                return;
            }
            if (addr == 0xA11200u)
            {
                bool release = (val & 0x0100) != 0;
                if (!release && !Z80ResetHeld) Ym.Reset();
                if (Z80ResetHeld && release && Z80 != null) Z80.Reset();
                Z80ResetHeld = !release;
                return;
            }

            if ((addr & 0xE700E0u) == 0xC00000u)
            {
                uint port = addr & 0x1Fu;
                if (port < 4) Vdp.WriteData16(val);
                else if (port < 8) Vdp.WriteControl16(val);
                else if (port == 0x10 || port == 0x12 || port == 0x14 || port == 0x16) Psg.Write((byte)(val & 0xFF));
                return;
            }

            if (addr >= 0xE00000u)
            {
                uint a = addr & 0xFFFFu;
                Ram68k[a] = (byte)(val >> 8);
                Ram68k[a + 1] = (byte)(val & 0xFF);
                return;
            }

            Write8(addr, (byte)(val >> 8));
            Write8(addr + 1, (byte)(val & 0xFF));
        }

        public void Write32(uint addr, uint val)
        {
            Write16(addr, (ushort)(val >> 16));
            Write16(addr + 2, (ushort)(val & 0xFFFF));
        }

        // =====================================================================
        // IZ80Bus implementation
        // =====================================================================

        private void WriteZ80BankBit(byte val)
        {
            _z80BankReg = ((_z80BankReg >> 1) | (((uint)(val & 1)) << 8)) & 0x1FFu;
            _z80BankShiftPos = (_z80BankShiftPos + 1) % 9;
        }

        public byte ReadZ80(ushort addr)
        {
            if (addr < 0x4000) return Z80Ram[addr & 0x1FFF];
            if (addr >= 0x4000 && addr <= 0x5FFF) return Ym.ReadStatus();
            if (addr >= 0x8000)
            {
                uint m68kAddr = (_z80BankReg << 15) | (uint)(addr & 0x7FFF);
                return Read8(m68kAddr);
            }
            return 0xFF;
        }

        public void WriteZ80(ushort addr, byte val)
        {
            if (addr < 0x4000)
            {
                Z80Ram[addr & 0x1FFF] = val;
            }
            else if (addr >= 0x4000 && addr <= 0x5FFF)
            {
                Ym.WritePort(addr & 3, val);
            }
            else if (addr >= 0x6000 && addr <= 0x60FF)
            {
                WriteZ80BankBit(val);
            }
            else if ((addr & 0xFFF9) == 0x7F11)
            {
                Psg.Write(val);
            }
            else if (addr >= 0x8000)
            {
                uint m68kAddr = (_z80BankReg << 15) | (uint)(addr & 0x7FFF);
                Write8(m68kAddr, val);
            }
        }

        // =====================================================================
        // Dev Memory Hex Viewer Helper
        // =====================================================================

        public int GetRegionSize(string region)
        {
            if (region == "68K RAM") return Ram68k.Length;
            if (region == "VRAM") return Vdp.Vram.Length;
            if (region == "CRAM") return Vdp.Cram.Length * 2;
            if (region == "VSRAM") return Vdp.Vsram.Length * 2;
            if (region == "Z80 RAM") return Z80Ram.Length;
            if (region == "ROM") return Rom.Length;
            if (region == "SRAM") return Sram.Length;
            return 0;
        }

        public byte ReadRegionByte(string region, uint offset)
        {
            if (region == "68K RAM") return Ram68k[offset & 0xFFFFu];
            if (region == "VRAM") return Vdp.Vram[offset & 0xFFFFu];
            if (region == "CRAM")
            {
                uint idx = (offset >> 1) & 0x3Fu;
                ushort w = Vdp.Cram[idx];
                return ((offset & 1) == 0) ? (byte)(w >> 8) : (byte)(w & 0xFF);
            }
            if (region == "VSRAM")
            {
                uint idx = offset >> 1;
                if (idx >= 40) return 0;
                ushort w = Vdp.Vsram[idx];
                return ((offset & 1) == 0) ? (byte)(w >> 8) : (byte)(w & 0xFF);
            }
            if (region == "Z80 RAM") return Z80Ram[offset & 0x1FFFu];
            if (region == "ROM") return (offset < (uint)Rom.Length) ? Rom[offset] : (byte)0xFF;
            if (region == "SRAM") return Sram[offset & 0xFFFFu];
            return 0;
        }
    }
}
