using System;
using System.Collections.Generic;
using System.Text;

namespace Psmd.Core
{
    public static class BuiltInDemoRom
    {
        private class MiniAsm
        {
            public readonly byte[] Buf = new byte[65536];
            public int Pc = 0x200;
            private readonly Dictionary<string, int> _labels = new Dictionary<string, int>();
            private readonly List<KeyValuePair<int, string>> _fixups = new List<KeyValuePair<int, string>>();

            public void Align(int align)
            {
                while ((Pc % align) != 0) Buf[Pc++] = 0;
            }

            public void Label(string name)
            {
                _labels[name] = Pc;
            }

            public void W(ushort val)
            {
                Buf[Pc++] = (byte)(val >> 8);
                Buf[Pc++] = (byte)(val & 0xFF);
            }

            public void L(uint val)
            {
                W((ushort)(val >> 16));
                W((ushort)(val & 0xFFFF));
            }

            public void B(byte val)
            {
                Buf[Pc++] = val;
            }

            public void BraW(string label)
            {
                W(0x6000);
                _fixups.Add(new KeyValuePair<int, string>(Pc, label));
                W(0);
            }

            public void BccW(ushort condOpcode, string label)
            {
                // condOpcode e.g. 0x6700 (BEQ), 0x6600 (BNE), 0x6D00 (BLT)
                W(condOpcode);
                _fixups.Add(new KeyValuePair<int, string>(Pc, label));
                W(0);
            }

            public void BsrW(string label)
            {
                W(0x6100);
                _fixups.Add(new KeyValuePair<int, string>(Pc, label));
                W(0);
            }

            public void LeaLabel(int aReg, string label)
            {
                // LEA (d16,PC), An => 0100 rrr 111 111 010
                W((ushort)(0x41FA | (aReg << 9)));
                _fixups.Add(new KeyValuePair<int, string>(Pc, label));
                W(0);
            }

            public void Resolve()
            {
                foreach (KeyValuePair<int, string> kv in _fixups)
                {
                    int patchAddr = kv.Key;
                    int target = _labels[kv.Value];
                    short disp = (short)(target - patchAddr);
                    Buf[patchAddr] = (byte)(disp >> 8);
                    Buf[patchAddr + 1] = (byte)(disp & 0xFF);
                }
            }
        }

        private static void WriteAscii(byte[] buf, int offset, string text, int len)
        {
            byte[] bytes = Encoding.ASCII.GetBytes(text);
            for (int i = 0; i < len; i++)
                buf[offset + i] = (i < bytes.Length) ? bytes[i] : (byte)' ';
        }

        public static byte[] Build()
        {
            MiniAsm a = new MiniAsm();

            // Vector table
            a.Buf[0] = 0x00; a.Buf[1] = 0xFF; a.Buf[2] = 0xFE; a.Buf[3] = 0x00; // SSP = $00FFFE00
            a.Buf[4] = 0x00; a.Buf[5] = 0x00; a.Buf[6] = 0x02; a.Buf[7] = 0x00; // PC  = $00000200
            // Level 4 H-Int ($70) -> $208
            a.Buf[0x70] = 0x00; a.Buf[0x71] = 0x00; a.Buf[0x72] = 0x02; a.Buf[0x73] = 0x08;
            // Level 6 V-Int ($78) -> $20A
            a.Buf[0x78] = 0x00; a.Buf[0x79] = 0x00; a.Buf[0x7A] = 0x02; a.Buf[0x7B] = 0x0A;

            // Header
            WriteAscii(a.Buf, 0x100, "SEGA MEGA DRIVE ", 16);
            WriteAscii(a.Buf, 0x110, "(C)PSMD 2026.DEC", 16);
            WriteAscii(a.Buf, 0x120, "PSMD STEREO & VDP HARDWARE TEST DEMO", 48);
            WriteAscii(a.Buf, 0x150, "PSMD STEREO & VDP HARDWARE TEST DEMO", 48);
            WriteAscii(a.Buf, 0x180, "GM PSMD-0001-00", 14);
            WriteAscii(a.Buf, 0x1F0, "JUE", 16);

            // $0200: Entry -> BRA.W Main (4 bytes)
            a.Pc = 0x200;
            a.BraW("Main");
            a.W(0x4E71); // NOP pad to $208

            // $0208: H-Int RTE
            a.Pc = 0x208;
            a.W(0x4E73); // RTE

            // $020A: V-Int handler
            a.Pc = 0x20A;
            a.W(0x31FC); a.W(0x0001); a.W(0x0000); // MOVE.W #1, ($FF0000).W -> wait: ($0000).W is $00000000! Use ($FF0000).L = 0x33FC
            a.Pc = 0x20A;
            a.W(0x33FC); a.W(0x0001); a.L(0x00FF0000); // MOVE.W #1, ($00FF0000).L
            a.W(0x5279); a.L(0x00FF0002);              // ADDQ.W #1, ($00FF0002).L
            a.W(0x4E73);                               // RTE

            // Main program
            a.Label("Main");
            a.W(0x46FC); a.W(0x2700);                  // MOVE.W #$2700, SR

            // Clear Work RAM $FF0000..$FF03FF
            a.W(0x41F9); a.L(0x00FF0000);              // LEA $00FF0000, A0
            a.W(0x303C); a.W(255);                     // MOVE.W #255, D0 (255+1 longs)
            a.Label("ClrRam");
            a.W(0x4298);                               // CLR.L (A0)+
            a.W(0x51C8); a.W(0xFFFC);                  // DBRA D0, ClrRam

            // Request Z80 Bus & Release Z80 Reset so 68K can drive YM2612
            a.W(0x33FC); a.W(0x0100); a.L(0x00A11100); // MOVE.W #$0100, $A11100
            a.W(0x33FC); a.W(0x0100); a.L(0x00A11200); // MOVE.W #$0100, $A11200

            // Setup VDP Registers via A4 = $C00004, A5 = $C00000
            a.W(0x49F9); a.L(0x00C00004);              // LEA $C00004, A4
            a.W(0x4BF9); a.L(0x00C00000);              // LEA $C00000, A5

            ushort[] vdpInit = new ushort[]
            {
                0x8004, // Reg 0: Mode1
                0x8174, // Reg 1: Display ON, VInt ON, DMA ON
                0x8230, // Reg 2: Plane A = $C000
                0x8300, // Reg 3: Window = $0000
                0x8407, // Reg 4: Plane B = $E000
                0x857C, // Reg 5: SAT = $F800
                0x8700, // Reg 7: BG color = 0
                0x8AFF, // Reg 10: HInt off
                0x8B00, // Reg 11: Full HScroll, Full VScroll
                0x8C81, // Reg 12: H40 (320px)
                0x8D3F, // Reg 13: HScroll table = $FC00
                0x8F02, // Reg 15: Auto-inc = 2
                0x9001, // Reg 16: Plane size 64x32
                0x9100, // Reg 17: Window H=0
                0x9200  // Reg 18: Window V=0
            };
            for (int i = 0; i < vdpInit.Length; i++)
            {
                a.W(0x38BC); a.W(vdpInit[i]);          // MOVE.W #imm, (A4)
            }

            // Load CRAM (64 words) -> $C0000000
            a.W(0x28BC); a.L(0xC0000000);              // MOVE.L #$C0000000, (A4)
            a.LeaLabel(0, "PaletteData");
            a.W(0x703F);                               // MOVEQ #63, D0
            a.Label("LoadPal");
            a.W(0x3A98);                               // MOVE.W (A0)+, (A5)
            a.W(0x51C8); a.W(0xFFFC);                  // DBRA D0, LoadPal

            // Load Tiles into VRAM @ $0000 -> $40000000 (16 tiles * 16 words = 256 words)
            a.W(0x28BC); a.L(0x40000000);              // MOVE.L #$40000000, (A4)
            a.LeaLabel(0, "TileData");
            a.W(0x303C); a.W(255);                     // MOVE.W #255, D0
            a.Label("LoadTiles");
            a.W(0x3A98);                               // MOVE.W (A0)+, (A5)
            a.W(0x51C8); a.W(0xFFFC);                  // DBRA D0, LoadTiles

            // Fill Plane B ($E000 -> cmd $60000003) with starry/grid sky (64x32 = 2048 words)
            a.W(0x28BC); a.L(0x60000003);              // MOVE.L #$60000003, (A4)
            a.W(0x7200);                               // MOVEQ #0, D1 (index)
            a.W(0x303C); a.W(2047);                    // MOVE.W #2047, D0
            a.Label("FillPlaneB");
            // Pattern: (D1 & 7) == 0 -> star tile 1 or 2, else tile 0
            a.W(0x3401);                               // MOVE.W D1, D2
            a.W(0x0242); a.W(0x0007);                  // ANDI.W #7, D2
            a.BccW(0x6600, "StarSkip");                // BNE.W StarSkip
            a.W(0x3ABC); a.W(0x2001);                  // MOVE.W #$2001, (A5) (Pal1 Tile 1)
            a.BraW("StarNext");
            a.Label("StarSkip");
            a.W(0x3401);                               // MOVE.W D1, D2
            a.W(0x0242); a.W(0x001F);                  // ANDI.W #$1F, D2
            a.W(0x0C42); a.W(0x000B);                  // CMPI.W #11, D2
            a.BccW(0x6600, "BlankB");
            a.W(0x3ABC); a.W(0x4002);                  // MOVE.W #$4002, (A5) (Pal2 Tile 2)
            a.BraW("StarNext");
            a.Label("BlankB");
            a.W(0x3ABC); a.W(0x0000);                  // MOVE.W #0, (A5)
            a.Label("StarNext");
            a.W(0x5241);                               // ADDQ.W #1, D1
            a.W(0x51C8); a.W(0xFFDC);                  // wait - manual DBRA offset is dangerous! Use BccW or Label!
            // Fix: rewrite DBRA using SUBQ + BNE.W
            a.Pc -= 4;
            a.W(0x5340);                               // SUBQ.W #1, D0
            a.BccW(0x6C00, "FillPlaneB");              // BGE.W FillPlaneB (Wait: 0x6C00 is BGE!)

            // Fill Plane A ($C000 -> cmd $40000003) with horizon + checkered perspective floor (rows 20..27)
            a.W(0x28BC); a.L(0x40000003);              // MOVE.L #$40000003, (A4)
            a.W(0x7200);                               // MOVEQ #0, D1 (cell counter 0..2047)
            a.Label("FillPlaneA");
            a.W(0x3401);                               // MOVE.W D1, D2
            a.W(0xE84A);                               // LSR.W #4, D2 -> wait: row = D1 >> 6 (64 tiles/row)
            a.Pc -= 2;
            a.W(0xEC4A);                               // LSR.W #6, D2 (row 0..31)
            a.W(0x0C42); a.W(20);                      // CMPI.W #20, D2
            a.BccW(0x6D00, "PlaneATop");               // BLT.W PlaneATop
            a.BccW(0x6700, "PlaneAHorizon");           // BEQ.W PlaneAHorizon
            // Checker floor: alternate tile 3 and 4
            a.W(0x3601);                               // MOVE.W D1, D3
            a.W(0x4242);                               // CLR.W D2 (wait: XOR row & col parity)
            a.Pc -= 2;
            a.W(0x3401);                               // MOVE.W D1, D2
            a.W(0xEC4A);                               // LSR.W #6, D2
            a.W(0xB543);                               // EOR.W D2, D3
            a.W(0x0803); a.W(0x0000);                  // BTST #0, D3
            a.BccW(0x6700, "FloorAlt");
            a.W(0x3ABC); a.W(0x8003);                  // MOVE.W #$8003, (A5) (High prio tile 3)
            a.BraW("PlaneANext");
            a.Label("FloorAlt");
            a.W(0x3ABC); a.W(0x8004);                  // MOVE.W #$8004, (A5) (High prio tile 4)
            a.BraW("PlaneANext");
            a.Label("PlaneAHorizon");
            a.W(0x3ABC); a.W(0xA005);                  // MOVE.W #$A005, (A5) (Pal1 High prio horizon bar)
            a.BraW("PlaneANext");
            a.Label("PlaneATop");
            // Top bar on row 1
            a.W(0x0C42); a.W(1);                       // CMPI.W #1, D2
            a.BccW(0x6600, "PlaneAEmpty");
            a.W(0x3ABC); a.W(0x4005);                  // MOVE.W #$4005, (A5) (Pal2 top neon bar)
            a.BraW("PlaneANext");
            a.Label("PlaneAEmpty");
            a.W(0x3ABC); a.W(0x0000);
            a.Label("PlaneANext");
            a.W(0x5241);                               // ADDQ.W #1, D1
            a.W(0x0C41); a.W(2048);                    // CMPI.W #2048, D1
            a.BccW(0x6D00, "FillPlaneA");              // BLT.W FillPlaneA

            // Initialize YM2612 instruments (via subroutine)
            a.BsrW("InitYm2612");

            // Initialize manual Sprite 0 position in RAM ($FF0010 = X, $FF0012 = Y)
            a.W(0x33FC); a.W(280); a.L(0x00FF0010);    // X = 280 (screen 152)
            a.W(0x33FC); a.W(220); a.L(0x00FF0012);    // Y = 220 (screen 92)

            // Enable V-Int interrupts (SR = $2000)
            a.W(0x46FC); a.W(0x2000);

            // =================================================================
            // MAIN LOOP
            // =================================================================
            a.Label("MainLoop");
            a.W(0x4279); a.L(0x00FF0000);              // CLR.W ($FF0000).L
            a.Label("WaitVBlank");
            a.W(0x4A79); a.L(0x00FF0000);              // TST.W ($FF0000).L
            a.BccW(0x6700, "WaitVBlank");              // BEQ.W WaitVBlank

            // Update HScroll ($FC00 -> cmd $7C000003)
            a.W(0x28BC); a.L(0x7C000003);              // MOVE.L #$7C000003, (A4)
            a.W(0x3039); a.L(0x00FF0002);              // MOVE.W ($FF0002).L, D0 (frame)
            a.W(0x3200);                               // MOVE.W D0, D1
            a.W(0x4441);                               // NEG.W D1 (Plane A scrolls left -frame*2)
            a.W(0xE349);                               // LSL.W #1, D1
            a.W(0x3A81);                               // MOVE.W D1, (A5) (Plane A HScroll)
            a.W(0xE248);                               // LSR.W #1, D0 (Plane B scrolls right frame/2)
            a.W(0x3A80);                               // MOVE.W D0, (A5) (Plane B HScroll)

            // Read Joypad 1 ($A10003) and move Sprite 0
            a.W(0x1039); a.L(0x00A10003);              // MOVE.B ($A10003).L, D0 (active low: 0=Up,1=Dn,2=Lt,3=Rt)
            a.W(0x0800); a.W(0);                       // BTST #0, D0 (Up)
            a.BccW(0x6600, "NotUp");
            a.W(0x5579); a.L(0x00FF0012);              // SUBQ.W #2, ($FF0012).L
            a.Label("NotUp");
            a.W(0x0800); a.W(1);                       // BTST #1, D0 (Down)
            a.BccW(0x6600, "NotDown");
            a.W(0x5479); a.L(0x00FF0012);              // ADDQ.W #2, ($FF0012).L
            a.Label("NotDown");
            a.W(0x0800); a.W(2);                       // BTST #2, D0 (Left)
            a.BccW(0x6600, "NotLeft");
            a.W(0x5579); a.L(0x00FF0010);              // SUBQ.W #2, ($FF0010).L
            a.Label("NotLeft");
            a.W(0x0800); a.W(3);                       // BTST #3, D0 (Right)
            a.BccW(0x6600, "NotRight");
            a.W(0x5479); a.L(0x00FF0010);              // ADDQ.W #2, ($FF0010).L
            a.Label("NotRight");

            // Update 8 Sprites in SAT ($F800 -> cmd $78000003)
            a.W(0x28BC); a.L(0x78000003);              // MOVE.L #$78000003, (A4)
            a.LeaLabel(1, "SineTable");                // LEA SineTable(PC), A1

            // Sprite 0 (player-controlled 2x2 orb, Tile 6, Pal 1)
            a.W(0x3AB9); a.L(0x00FF0012);              // MOVE.W ($FF0012).L, (A5) (Y)
            a.W(0x3ABC); a.W(0x0501);                  // MOVE.W #$0501, (A5) (2x2 size, link=1)
            a.W(0x3ABC); a.W(0xA006);                  // MOVE.W #$A006, (A5) (Pri=1, Pal=1, Tile=6)
            a.W(0x3AB9); a.L(0x00FF0010);              // MOVE.W ($FF0010).L, (A5) (X)

            // Sprites 1..7 orbiting Lissajous wave
            a.W(0x7401);                               // MOVEQ #1, D2 (sprite idx 1..7)
            a.Label("SprLoop");
            a.W(0x3039); a.L(0x00FF0002);              // MOVE.W frame, D0
            a.W(0x3602);                               // MOVE.W D2, D3
            a.W(0xE74B);                               // LSL.W #3, D3 (idx * 8 phase offset)
            a.W(0xD043);                               // ADD.W D3, D0
            a.W(0x0240); a.W(0x003F);                  // ANDI.W #63, D0
            a.W(0xD040);                               // ADD.W D0, D0 (word offset)
            a.W(0x3231); a.W(0x0000);                  // MOVE.W (0,A1,D0.W), D1 (sin)
            a.W(0x0641); a.W(220);                     // ADDI.W #220, D1 (Y)
            a.W(0x3A81);                               // MOVE.W D1, (A5) (Y)
            // Size + Link
            a.W(0x3202);                               // MOVE.W D2, D1
            a.W(0x0C41); a.W(7);                       // CMPI.W #7, D1
            a.BccW(0x6600, "SprLinkNext");
            a.W(0x3ABC); a.W(0x0500);                  // MOVE.W #$0500, (A5) (link=0 end)
            a.BraW("SprAttr");
            a.Label("SprLinkNext");
            a.W(0x5241);                               // ADDQ.W #1, D1
            a.W(0x0641); a.W(0x0500);                  // ADDI.W #$0500, D1
            a.W(0x3A81);                               // MOVE.W D1, (A5)
            a.Label("SprAttr");
            // Tile/Pal alternating
            a.W(0x3202);                               // MOVE.W D2, D1
            a.W(0x0241); a.W(0x0003);                  // ANDI.W #3, D1
            a.W(0xEB49);                               // LSL.W #5, D1
            a.W(0x0241); a.W(0x0060);                  // pal bits? Wait: pal is bits 14..13!
            a.Pc -= 6;
            a.W(0xE149);                               // LSL.W #8, D1
            a.W(0xEB49);                               // LSL.W #5, D1 (total <<13)
            a.W(0x0641); a.W(0x8006);                  // ADDI.W #$8006, D1
            a.W(0x3A81);                               // MOVE.W D1, (A5)
            // X position = 160 + cos(t) + offset
            a.W(0x3039); a.L(0x00FF0002);              // MOVE.W frame, D0
            a.W(0x3602); a.W(0xE74B); a.W(0xD043);     // + idx*8
            a.W(0x0640); a.W(16);                      // +16 (cosine)
            a.W(0x0240); a.W(0x003F);                  // & 63
            a.W(0xD040);                               // * 2
            a.W(0x3231); a.W(0x0000);                  // MOVE.W (0,A1,D0.W), D1
            a.W(0xE349);                               // LSL.W #1, D1 (wider X swing)
            a.W(0x0641); a.W(280);                     // ADDI.W #280, D1
            a.W(0x3A81);                               // MOVE.W D1, (A5)

            a.W(0x5242);                               // ADDQ.W #1, D2
            a.W(0x0C42); a.W(8);                       // CMPI.W #8, D2
            a.BccW(0x6D00, "SprLoop");                 // BLT.W SprLoop

            // Update Stereo FM + PSG Sequencer
            a.BsrW("StepMusic");

            a.BraW("MainLoop");

            // =================================================================
            // Subroutine: InitYm2612
            // =================================================================
            a.Label("InitYm2612");
            a.W(0x41F9); a.L(0x00A04000);              // LEA $A04000, A0
            a.LeaLabel(1, "YmInitTable");
            a.Label("YmInitLoop");
            a.W(0x1019);                               // MOVE.B (A1)+, D0 (port/reg: 0xFF = end)
            a.W(0x0C00); a.W(0x00FF);                  // CMPI.B #$FF, D0
            a.BccW(0x6700, "YmInitDone");
            a.W(0x1219);                               // MOVE.B (A1)+, D1 (reg)
            a.W(0x1419);                               // MOVE.B (A1)+, D2 (val)
            a.W(0x4A00);                               // TST.B D0
            a.BccW(0x6600, "YmPart2");
            a.W(0x1141); a.W(0x0000);                  // MOVE.B D1, (0,A0)
            a.W(0x1142); a.W(0x0001);                  // MOVE.B D2, (1,A0)
            a.BraW("YmInitLoop");
            a.Label("YmPart2");
            a.W(0x1141); a.W(0x0002);                  // MOVE.B D1, (2,A0)
            a.W(0x1142); a.W(0x0003);                  // MOVE.B D2, (3,A0)
            a.BraW("YmInitLoop");
            a.Label("YmInitDone");
            a.W(0x4E75);                               // RTS

            // =================================================================
            // Helper: WriteYm0(D1=reg, D2=val), WriteYm1(D1=reg, D2=val)
            // =================================================================
            a.Label("WriteYm0");
            a.W(0x41F9); a.L(0x00A04000);
            a.W(0x1141); a.W(0x0000);
            a.W(0x1142); a.W(0x0001);
            a.W(0x4E75);

            a.Label("WriteYm1");
            a.W(0x41F9); a.L(0x00A04000);
            a.W(0x1141); a.W(0x0002);
            a.W(0x1142); a.W(0x0003);
            a.W(0x4E75);

            // =================================================================
            // Subroutine: StepMusic (Stereo FM + PSG)
            // =================================================================
            a.Label("StepMusic");
            // Check tick divider ($FF0004)
            a.W(0x3039); a.L(0x00FF0002);              // MOVE.W frame, D0
            a.W(0x0240); a.W(0x0007);                  // ANDI.W #7, D0 (8 frames per step)
            a.BccW(0x6600, "MusicDecay");              // BNE.W MusicDecay

            // Step index in $FF0006 (0..15)
            a.W(0x3839); a.L(0x00FF0006);              // MOVE.W step, D4
            a.W(0x0244); a.W(0x000F);                  // ANDI.W #15, D4

            // --- FM Ch1 (Left): Lead ---
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x0000); // KeyOff Ch0
            a.BsrW("WriteYm0");
            a.LeaLabel(1, "LeadNotes");
            a.W(0x3604); a.W(0xD643);                  // MOVE.W D4, D3; ADD.W D3, D3
            a.W(0x3A31); a.W(0x3000);                  // MOVE.W (0,A1,D3.W), D5
            // Write A4 (high byte), A0 (low byte)
            a.W(0x123C); a.W(0x00A4); a.W(0x3405); a.W(0xE04A); // LSR #8, D2
            a.BsrW("WriteYm0");
            a.W(0x123C); a.W(0x00A0); a.W(0x3405);
            a.BsrW("WriteYm0");
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x00F0); // KeyOn Ch0
            a.BsrW("WriteYm0");

            // --- FM Ch2 (Right): Harmony ---
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x0001); // KeyOff Ch1
            a.BsrW("WriteYm0");
            a.LeaLabel(1, "HarmNotes");
            a.W(0x3A31); a.W(0x3000);                  // MOVE.W (0,A1,D3.W), D5
            a.W(0x123C); a.W(0x00A5); a.W(0x3405); a.W(0xE04A);
            a.BsrW("WriteYm0");
            a.W(0x123C); a.W(0x00A1); a.W(0x3405);
            a.BsrW("WriteYm0");
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x00F1); // KeyOn Ch1
            a.BsrW("WriteYm0");

            // --- FM Ch3 (Center): Bass ---
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x0002); // KeyOff Ch2
            a.BsrW("WriteYm0");
            a.LeaLabel(1, "BassNotes");
            a.W(0x3A31); a.W(0x3000);
            a.W(0x123C); a.W(0x00A6); a.W(0x3405); a.W(0xE04A);
            a.BsrW("WriteYm0");
            a.W(0x123C); a.W(0x00A2); a.W(0x3405);
            a.BsrW("WriteYm0");
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x00F2); // KeyOn Ch2
            a.BsrW("WriteYm0");

            // --- FM Ch4 (Part II, Ch0): Stereo Ping-Pong Arpeggio L <-> R ---
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x0004); // KeyOff Ch3 (0x04)
            a.BsrW("WriteYm0");
            // Alternate Pan L ($80) vs R ($40) based on bit 0 of D4
            a.W(0x123C); a.W(0x00B4);
            a.W(0x0804); a.W(0);                       // BTST #0, D4
            a.BccW(0x6700, "PanLeft");
            a.W(0x143C); a.W(0x0040);                  // Right only
            a.BraW("PanWrite");
            a.Label("PanLeft");
            a.W(0x143C); a.W(0x0080);                  // Left only
            a.Label("PanWrite");
            a.BsrW("WriteYm1");

            a.LeaLabel(1, "ArpNotes");
            a.W(0x3A31); a.W(0x3000);
            a.W(0x123C); a.W(0x00A4); a.W(0x3405); a.W(0xE04A);
            a.BsrW("WriteYm1");
            a.W(0x123C); a.W(0x00A0); a.W(0x3405);
            a.BsrW("WriteYm1");
            a.W(0x123C); a.W(0x0028); a.W(0x143C); a.W(0x00F4); // KeyOn Ch3 (0xF4)
            a.BsrW("WriteYm0");

            // --- PSG Ch0 & Ch1 & Noise ---
            a.W(0x43F9); a.L(0x00C00011);              // LEA $C00011, A1
            a.LeaLabel(2, "PsgNotes");
            a.W(0x3A32); a.W(0x3000);                  // MOVE.W (0,A2,D3.W), D5 (10-bit period)
            // Latch tone ch0: 1000 xxxx
            a.W(0x3005); a.W(0x0240); a.W(0x000F); a.W(0x0040); a.W(0x0080); // ORI.W #$80, D0
            a.W(0x1280);                               // MOVE.B D0, (A1)
            a.W(0x3005); a.W(0xE848); a.W(0x0240); a.W(0x003F); // LSR.W #4, D0; ANDI #$3F
            a.W(0x1280);                               // MOVE.B D0, (A1)
            a.W(0x12BC); a.W(0x0093);                  // MOVE.B #$93, (A1) (Ch0 Vol=3)

            // PSG Ch1 octave lower (*2)
            a.W(0xE34D);                               // LSL.W #1, D5
            a.W(0x3005); a.W(0x0240); a.W(0x000F); a.W(0x0040); a.W(0x00A0); // ORI #$A0
            a.W(0x1280);
            a.W(0x3005); a.W(0xE848); a.W(0x0240); a.W(0x003F);
            a.W(0x1280);
            a.W(0x12BC); a.W(0x00B5);                  // Ch1 Vol=5

            // PSG Noise hi-hat / snare on every 2nd step
            a.W(0x0804); a.W(0);
            a.BccW(0x6600, "NoHat");
            a.W(0x12BC); a.W(0x00E4);                  // White noise fast
            a.W(0x12BC); a.W(0x00F4);                  // Noise Vol=4
            a.W(0x33FC); a.W(0x0004); a.L(0x00FF0008); // Store noise vol=4
            a.BraW("IncStep");
            a.Label("NoHat");
            a.W(0x12BC); a.W(0x00FF);                  // Noise off
            a.W(0x33FC); a.W(0x000F); a.L(0x00FF0008);

            a.Label("IncStep");
            a.W(0x5279); a.L(0x00FF0006);              // ADDQ.W #1, ($FF0006)
            a.W(0x4E75);

            // Fade PSG noise envelope on non-step frames
            a.Label("MusicDecay");
            a.W(0x3039); a.L(0x00FF0008);
            a.W(0x0C40); a.W(0x000F);
            a.BccW(0x6C00, "DecayDone");
            a.W(0x5440);                               // ADDQ.W #2, D0
            a.W(0x0C40); a.W(0x000F);
            a.BccW(0x6F00, "ClampOk");
            a.W(0x700F);
            a.Label("ClampOk");
            a.W(0x33C0); a.L(0x00FF0008);
            a.W(0x0000); a.W(0x00F0);                  // ORI.B #$F0, D0
            a.W(0x13C0); a.L(0x00C00011);              // MOVE.B D0, $C00011
            a.Label("DecayDone");
            a.W(0x4E75);

            // =================================================================
            // DATA TABLES
            // =================================================================
            a.Align(2);
            a.Label("PaletteData");
            ushort[] pal = new ushort[]
            {
                // Pal 0: Deep space & cyan-blue grid
                0x0200, 0x0400, 0x0620, 0x0840, 0x0A60, 0x0C80, 0x0EA2, 0x0EEC,
                0x0002, 0x0024, 0x0048, 0x006A, 0x008E, 0x04AE, 0x08CE, 0x0EEE,
                // Pal 1: Neon Gold / Magenta
                0x0000, 0x0048, 0x008C, 0x00CE, 0x02EE, 0x06EE, 0x0AEE, 0x0EEE,
                0x0404, 0x0808, 0x0C0C, 0x0E2E, 0x0E6E, 0x0EAE, 0x0ECE, 0x0EEE,
                // Pal 2: Emerald / Lime
                0x0000, 0x0020, 0x0060, 0x00A0, 0x00E0, 0x04E4, 0x08E8, 0x0CEC,
                0x0242, 0x0484, 0x06C6, 0x08E8, 0x0AEA, 0x0CEC, 0x0EEE, 0x0EEE,
                // Pal 3: Coral / Red-White
                0x0000, 0x0004, 0x0008, 0x000C, 0x002E, 0x026E, 0x06AE, 0x0EEE,
                0x0224, 0x0448, 0x066C, 0x088E, 0x0AAE, 0x0CCE, 0x0EEE, 0x0EEE
            };
            for (int i = 0; i < pal.Length; i++) a.W(pal[i]);

            a.Label("TileData");
            // Tile 0: Blank (16 words of 0)
            for (int i = 0; i < 16; i++) a.W(0x0000);
            // Tile 1: Small star (pixel at 3,3)
            for (int y = 0; y < 8; y++)
            {
                if (y == 3) { a.W(0x0007); a.W(0x0000); }
                else { a.W(0x0000); a.W(0x0000); }
            }
            // Tile 2: Bright twinkle star
            for (int y = 0; y < 8; y++)
            {
                if (y == 3) { a.W(0x0057); a.W(0x5000); }
                else if (y == 2 || y == 4) { a.W(0x0005); a.W(0x0000); }
                else { a.W(0x0000); a.W(0x0000); }
            }
            // Tile 3: Dark floor cell with grid border
            for (int y = 0; y < 8; y++)
            {
                if (y == 0) { a.W(0xCCCC); a.W(0xCCCC); }
                else { a.W(0xC999); a.W(0x9999); }
            }
            // Tile 4: Light floor cell with grid border
            for (int y = 0; y < 8; y++)
            {
                if (y == 0) { a.W(0xEEEE); a.W(0xEEEE); }
                else { a.W(0xEBBB); a.W(0xBBBB); }
            }
            // Tile 5: Neon horizon bar
            for (int y = 0; y < 8; y++)
            {
                ushort v = (y == 3 || y == 4) ? (ushort)0x7777 : (y == 2 || y == 5) ? (ushort)0x5555 : (ushort)0x2222;
                a.W(v); a.W(v);
            }
            // Tiles 6..9: 2x2 shaded glowing orb sprite (column-major: TL=6, BL=7, TR=8, BR=9)
            // Tile 6 (TL)
            uint[] orbTL = { 0x00000034, 0x00003456, 0x00345677, 0x03456777, 0x03567776, 0x34677765, 0x34677655, 0x34566554 };
            uint[] orbBL = { 0x34565544, 0x34555443, 0x34554433, 0x03444332, 0x03443322, 0x00333220, 0x00002200, 0x00000000 };
            uint[] orbTR = { 0x43000000, 0x65430000, 0x65543000, 0x65544300, 0x55444300, 0x54433340, 0x44333443, 0x43333443 };
            uint[] orbBR = { 0x44333343, 0x33332343, 0x33222343, 0x22223300, 0x22233000, 0x02230000, 0x00000000, 0x00000000 };
            uint[][] orb = { orbTL, orbBL, orbTR, orbBR };
            for (int t = 0; t < 4; t++)
            {
                for (int y = 0; y < 8; y++) a.L(orb[t][y]);
            }
            // Pad remaining up to 16 tiles
            for (int t = 10; t < 16; t++)
                for (int i = 0; i < 16; i++) a.W(0x1234);

            // 64-entry sine table (-48..+48)
            a.Label("SineTable");
            for (int i = 0; i < 64; i++)
            {
                short s = (short)Math.Round(48.0 * Math.Sin(2.0 * Math.PI * i / 64.0));
                a.W((ushort)s);
            }

            // YM2612 Note FNum/Block words (Block<<11 | FNum)
            // C4=0x2284, D4=0x22D4, E4=0x232E, F4=0x235E, G4=0x23C7, A4=0x243B, B4=0x24BF, C5=0x2A84
            a.Label("LeadNotes");
            ushort[] lead = { 0x2284, 0x232E, 0x23C7, 0x24BF, 0x2A84, 0x24BF, 0x23C7, 0x232E,
                              0x22D4, 0x235E, 0x243B, 0x2A84, 0x2AD4, 0x2A84, 0x243B, 0x235E };
            for (int i = 0; i < 16; i++) a.W(lead[i]);

            a.Label("HarmNotes");
            ushort[] harm = { 0x23C7, 0x24BF, 0x2A84, 0x232E, 0x23C7, 0x232E, 0x2284, 0x23C7,
                              0x243B, 0x2A84, 0x2B2E, 0x235E, 0x243B, 0x235E, 0x22D4, 0x243B };
            for (int i = 0; i < 16; i++) a.W(harm[i]);

            a.Label("BassNotes");
            ushort[] bass = { 0x1284, 0x1284, 0x1A84, 0x1284, 0x1284, 0x1284, 0x1A84, 0x1284,
                              0x12D4, 0x12D4, 0x1AD4, 0x12D4, 0x132E, 0x132E, 0x13C7, 0x132E };
            for (int i = 0; i < 16; i++) a.W(bass[i]);

            a.Label("ArpNotes");
            ushort[] arp =  { 0x2A84, 0x2B2E, 0x2BC7, 0x3284, 0x2BC7, 0x2B2E, 0x2A84, 0x2BC7,
                              0x2AD4, 0x2B5E, 0x2C3B, 0x32D4, 0x2C3B, 0x2B5E, 0x2AD4, 0x2C3B };
            for (int i = 0; i < 16; i++) a.W(arp[i]);

            a.Label("PsgNotes");
            ushort[] psg = { 427, 339, 285, 213, 285, 339, 427, 285,
                             380, 320, 254, 190, 254, 320, 380, 254 };
            for (int i = 0; i < 16; i++) a.W(psg[i]);

            // YM2612 Initial Instrument Patch Table (Part, Reg, Val; 0xFF ends)
            a.Label("YmInitTable");
            byte[] ymInit = new byte[]
            {
                0, 0x22, 0x09, // LFO on
                0, 0x2B, 0x00, // DAC off
                // Ch0 (Left Synth Lead, Alg 4, FB 5)
                0, 0xB0, 0x2C, 0, 0xB4, 0x80, // Left Pan!
                0, 0x30, 0x01, 0, 0x34, 0x01, 0, 0x38, 0x02, 0, 0x3C, 0x01,
                0, 0x40, 0x1A, 0, 0x44, 0x08, 0, 0x48, 0x1E, 0, 0x4C, 0x06,
                0, 0x50, 0x1F, 0, 0x54, 0x1F, 0, 0x58, 0x1F, 0, 0x5C, 0x1F,
                0, 0x60, 0x0C, 0, 0x64, 0x08, 0, 0x68, 0x0C, 0, 0x6C, 0x07,
                0, 0x70, 0x02, 0, 0x74, 0x02, 0, 0x78, 0x02, 0, 0x7C, 0x03,
                0, 0x80, 0x35, 0, 0x84, 0x36, 0, 0x88, 0x35, 0, 0x8C, 0x46,

                // Ch1 (Right Synth Harmony, Alg 2, FB 4)
                0, 0xB1, 0x22, 0, 0xB5, 0x40, // Right Pan!
                0, 0x31, 0x02, 0, 0x35, 0x01, 0, 0x39, 0x01, 0, 0x3D, 0x01,
                0, 0x41, 0x20, 0, 0x45, 0x18, 0, 0x49, 0x1A, 0, 0x4D, 0x08,
                0, 0x51, 0x1C, 0, 0x55, 0x1C, 0, 0x59, 0x1C, 0, 0x5D, 0x1E,
                0, 0x61, 0x0A, 0, 0x65, 0x0A, 0, 0x69, 0x08, 0, 0x6D, 0x06,
                0, 0x71, 0x02, 0, 0x75, 0x02, 0, 0x79, 0x02, 0, 0x7D, 0x03,
                0, 0x81, 0x46, 0, 0x85, 0x46, 0, 0x89, 0x46, 0, 0x8D, 0x46,

                // Ch2 (Center Punchy Bass, Alg 0, FB 6)
                0, 0xB2, 0x30, 0, 0xB6, 0xC0, // Center L+R Pan!
                0, 0x32, 0x01, 0, 0x36, 0x01, 0, 0x3A, 0x01, 0, 0x3E, 0x01,
                0, 0x42, 0x16, 0, 0x46, 0x18, 0, 0x4A, 0x14, 0, 0x4E, 0x04,
                0, 0x52, 0x1F, 0, 0x56, 0x1F, 0, 0x5A, 0x1F, 0, 0x5E, 0x1F,
                0, 0x62, 0x10, 0, 0x66, 0x0E, 0, 0x6A, 0x0E, 0, 0x6E, 0x09,
                0, 0x72, 0x04, 0, 0x76, 0x04, 0, 0x7A, 0x04, 0, 0x7E, 0x04,
                0, 0x82, 0x58, 0, 0x86, 0x58, 0, 0x8A, 0x58, 0, 0x8E, 0x58,

                // Ch3 (Part 1 Ch0: Ping-Pong Stereo Arpeggio, Alg 5, FB 3)
                1, 0xB0, 0x1D, 1, 0xB4, 0xC0,
                1, 0x30, 0x02, 1, 0x34, 0x01, 1, 0x38, 0x02, 1, 0x3C, 0x04,
                1, 0x40, 0x18, 1, 0x44, 0x0C, 1, 0x48, 0x0E, 1, 0x4C, 0x12,
                1, 0x50, 0x1F, 1, 0x54, 0x1F, 1, 0x58, 0x1F, 1, 0x5C, 0x1F,
                1, 0x60, 0x12, 1, 0x64, 0x12, 1, 0x68, 0x12, 1, 0x6C, 0x12,
                1, 0x70, 0x06, 1, 0x74, 0x06, 1, 0x78, 0x06, 1, 0x7C, 0x06,
                1, 0x80, 0x68, 1, 0x84, 0x68, 1, 0x88, 0x68, 1, 0x8C, 0x68,

                0xFF
            };
            for (int i = 0; i < ymInit.Length; i++) a.B(ymInit[i]);

            a.Resolve();
            return a.Buf;
        }
    }
}
