using System;
using System.Collections.Generic;

namespace Psmd.Core
{
    public class SpriteInfo
    {
        public int Index;
        public int X;
        public int Y;
        public int WidthTiles;
        public int HeightTiles;
        public int TileIndex;
        public int Palette;
        public bool Priority;
        public bool HFlip;
        public bool VFlip;
        public int Link;
    }

    public class Vdp
    {
        public const int MaxWidth = 320;
        public const int MaxHeight = 240;

        public readonly byte[] Vram = new byte[65536];
        public readonly ushort[] Cram = new ushort[64];
        public readonly ushort[] Vsram = new ushort[40];
        public readonly byte[] Regs = new byte[24];

        // Framebuffer: always 320x240 max, ActiveWidth x ActiveHeight used
        public readonly uint[] FrameBuffer = new uint[MaxWidth * MaxHeight];
        public int ActiveWidth { get; private set; }
        public int ActiveHeight { get; private set; }

        // Palette lookup ARGB
        private readonly uint[] _paletteNormal = new uint[64];
        private readonly uint[] _paletteShadow = new uint[64];
        private readonly uint[] _paletteHighlight = new uint[64];

        // Standard 3-bit DAC voltage curve on Sega Mega Drive
        private static readonly byte[] DacLevelsNormal = new byte[] { 0, 52, 87, 116, 144, 172, 206, 255 };
        private static readonly byte[] DacLevelsShadow = new byte[] { 0, 26, 43, 58, 72, 86, 103, 127 };
        private static readonly byte[] DacLevelsHighlight = new byte[] { 127, 153, 170, 185, 199, 213, 230, 255 };

        // Control port state
        private bool _ctrlPending = false;
        private ushort _ctrlFirstWord = 0;
        private byte _code = 0;
        private ushort _addr = 0;
        private bool _dmaFillPending = false;

        // Status flags
        public bool IsPal = false;
        public bool SvpActive = false;
        public bool InVBlank = false;
        public bool InHBlank = false;
        public bool VIntPending = false;
        public bool HIntPending = false;
        private bool _vIntStatusFlag = false;
        private bool _spriteOverflow = false;
        private bool _spriteCollision = false;
        private int _currentScanline = 0;
        private int _hIntCounter = 0;
        private int _hCounterPos = 0;

        // Callback to read 68K bus during DMA
        public Func<uint, ushort> DmaReadWord;

        // Scanline temp buffers (max 320 px)
        private readonly byte[] _lineColor = new byte[320];
        private readonly byte[] _lineSource = new byte[320]; // 0=BG, 1=B_lo, 2=A_lo, 3=Spr_lo, 4=B_hi, 5=A_hi, 6=Spr_hi
        private readonly byte[] _lineSh = new byte[320];     // 0=Shadow, 1=Normal, 2=Highlight
        private readonly bool[] _sprDrawn = new bool[320];

        public Vdp()
        {
            Reset();
        }

        public void Reset()
        {
            Array.Clear(Vram, 0, Vram.Length);
            Array.Clear(Cram, 0, Cram.Length);
            Array.Clear(Vsram, 0, Vsram.Length);
            Array.Clear(Regs, 0, Regs.Length);
            Array.Clear(FrameBuffer, 0, FrameBuffer.Length);

            // Sensible defaults
            Regs[1] = 0x04;  // Mode 5 (MD)
            Regs[12] = 0x81; // H40 (320px)
            Regs[15] = 0x02; // Auto-inc 2
            ActiveWidth = 320;
            ActiveHeight = 224;

            _ctrlPending = false;
            _ctrlFirstWord = 0;
            _code = 0;
            _addr = 0;
            _dmaFillPending = false;

            InVBlank = false;
            InHBlank = false;
            VIntPending = false;
            HIntPending = false;
            _vIntStatusFlag = false;
            _spriteOverflow = false;
            _spriteCollision = false;
            _currentScanline = 0;
            _hIntCounter = 0;

            RebuildAllPaletteColors();
        }

        public bool IsDisplayEnabled { get { return (Regs[1] & 0x40) != 0; } }
        public bool IsVIntEnabled { get { return (Regs[1] & 0x20) != 0; } }
        public bool IsHIntEnabled { get { return (Regs[0] & 0x10) != 0; } }
        public bool IsDmaEnabled { get { return (Regs[1] & 0x10) != 0; } }
        public bool IsH40 { get { return (Regs[12] & 0x01) != 0; } }
        public bool IsV30 { get { return (Regs[1] & 0x08) != 0 && IsPal; } }
        public bool IsShadowHighlight { get { return (Regs[12] & 0x08) != 0; } }

        public ushort ReadControl16()
        {
            _ctrlPending = false;
            ushort status = 0x3400; // FIFO empty (bit 9) + unused bits
            if (IsPal) status |= 0x0001;
            if (InHBlank) status |= 0x0004;
            if (InVBlank || !IsDisplayEnabled) status |= 0x0008;
            if (_spriteCollision) status |= 0x0020;
            if (_spriteOverflow) status |= 0x0040;
            if (_vIntStatusFlag) status |= 0x0080;

            // Reading status clears sprite collision/overflow & VInt status flag on hardware
            _spriteCollision = false;
            _spriteOverflow = false;
            _vIntStatusFlag = false;
            return status;
        }

        public void SetScanlineProgress(double frac)
        {
            if (frac < 0.0) frac = 0.0; else if (frac > 1.0) frac = 1.0;
            // Approximate MD H-Counter across active display + HBlank
            int maxH = IsH40 ? 210 : 170;
            _hCounterPos = (int)(frac * maxH) & 0xFF;
        }

        public ushort ReadHVCounter()
        {
            int v = _currentScanline;
            if (v > 0xEA && !IsPal) v -= 6;
            return (ushort)(((v & 0xFF) << 8) | (_hCounterPos & 0xFF));
        }

        public void WriteControl16(ushort val)
        {
            if (!_ctrlPending)
            {
                if ((val & 0xC000) == 0x8000)
                {
                    // Register write
                    int reg = (val >> 8) & 0x1F;
                    byte data = (byte)(val & 0xFF);
                    if (reg < 24)
                    {
                        Regs[reg] = data;
                        ActiveWidth = IsH40 ? 320 : 256;
                        ActiveHeight = IsV30 ? 240 : 224;
                    }
                    _code = 0;
                    return;
                }
                _ctrlFirstWord = val;
                _ctrlPending = true;
            }
            else
            {
                _ctrlPending = false;
                _code = (byte)(((_ctrlFirstWord >> 14) & 0x03) | ((val >> 2) & 0x3C));
                _addr = (ushort)((_ctrlFirstWord & 0x3FFF) | ((val & 0x03) << 14));

                if ((_code & 0x20) != 0 && IsDmaEnabled)
                {
                    int dmaMode = (Regs[23] >> 6) & 0x03;
                    if (dmaMode == 2)
                    {
                        // VRAM Fill: wait for next Data Port write
                        _dmaFillPending = true;
                    }
                    else if (dmaMode == 3)
                    {
                        ExecuteDmaCopy();
                    }
                    else
                    {
                        ExecuteDma68kToVdp();
                    }
                }
            }
        }

        public ushort ReadData16()
        {
            _ctrlPending = false;
            ushort result = 0;
            int target = _code & 0x0F;

            if (target == 0x00) // VRAM read
            {
                int a = _addr & 0xFFFE;
                result = (ushort)((Vram[a] << 8) | Vram[a + 1]);
            }
            else if (target == 0x08) // CRAM read
            {
                int idx = (_addr >> 1) & 0x3F;
                result = Cram[idx];
            }
            else if (target == 0x04) // VSRAM read
            {
                int idx = (_addr >> 1) & 0x3F;
                if (idx < 40) result = Vsram[idx];
            }

            _addr = (ushort)(_addr + Regs[15]);
            return result;
        }

        public void WriteData16(ushort val)
        {
            _ctrlPending = false;

            if (_dmaFillPending)
            {
                _dmaFillPending = false;
                ExecuteDmaFill(val);
                return;
            }

            int target = _code & 0x0F;
            if (target == 0x01) // VRAM write
            {
                int a = _addr & 0xFFFE;
                if ((_addr & 1) != 0)
                {
                    Vram[a] = (byte)(val & 0xFF);
                    Vram[a + 1] = (byte)(val >> 8);
                }
                else
                {
                    Vram[a] = (byte)(val >> 8);
                    Vram[a + 1] = (byte)(val & 0xFF);
                }
            }
            else if (target == 0x03) // CRAM write
            {
                int idx = (_addr >> 1) & 0x3F;
                Cram[idx] = (ushort)(val & 0x0EEE);
                UpdatePaletteColor(idx);
            }
            else if (target == 0x05) // VSRAM write
            {
                int idx = (_addr >> 1) & 0x3F;
                if (idx < 40) Vsram[idx] = (ushort)(val & 0x07FF);
            }

            _addr = (ushort)(_addr + Regs[15]);
        }

        private void ExecuteDma68kToVdp()
        {
            int len = Regs[19] | (Regs[20] << 8);
            if (len == 0) len = 0x10000;

            uint src = (uint)((Regs[21] << 1) | (Regs[22] << 9) | ((Regs[23] & 0x7F) << 17));
            int target = _code & 0x0F;
            byte autoInc = Regs[15];

            if (SvpActive && (Regs[23] & 0x60) == 0)
            {
                // SVP cartridge bus ($000000-$3FFFFF) 1-word DMA delay: first slot is dropped and length decremented.
                _addr = (ushort)(_addr + autoInc);
                len--;
                if (len <= 0)
                {
                    Regs[19] = 0;
                    Regs[20] = 0;
                    return;
                }
            }

            for (int i = 0; i < len; i++)
            {
                ushort word = (DmaReadWord != null) ? DmaReadWord(src) : (ushort)0;

                if (target == 0x01)
                {
                    int a = _addr & 0xFFFE;
                    Vram[a] = (byte)(word >> 8);
                    Vram[a + 1] = (byte)(word & 0xFF);
                }
                else if (target == 0x03)
                {
                    int idx = (_addr >> 1) & 0x3F;
                    Cram[idx] = (ushort)(word & 0x0EEE);
                    UpdatePaletteColor(idx);
                }
                else if (target == 0x05)
                {
                    int idx = (_addr >> 1) & 0x3F;
                    if (idx < 40) Vsram[idx] = (ushort)(word & 0x07FF);
                }

                _addr = (ushort)(_addr + autoInc);
                // 68K DMA source increments within 128KB bank (bits 16..1 wrap, 23..17 stay)
                src = (src & 0xFE0000u) | ((src + 2u) & 0x01FFFFu);
            }

            Regs[19] = 0;
            Regs[20] = 0;
        }

        private void ExecuteDmaFill(ushort val)
        {
            int len = Regs[19] | (Regs[20] << 8);
            if (len == 0) len = 0x10000;
            byte autoInc = Regs[15];

            // First write uses full word at addr
            int a0 = _addr & 0xFFFE;
            Vram[a0] = (byte)(val >> 8);
            Vram[a0 + 1] = (byte)(val & 0xFF);

            byte fillByte = (byte)(val >> 8);
            for (int i = 0; i < len; i++)
            {
                Vram[_addr ^ 1] = fillByte;
                _addr = (ushort)(_addr + autoInc);
            }

            Regs[19] = 0;
            Regs[20] = 0;
        }

        private void ExecuteDmaCopy()
        {
            int len = Regs[19] | (Regs[20] << 8);
            if (len == 0) len = 0x10000;
            ushort src = (ushort)(Regs[21] | (Regs[22] << 8));
            byte autoInc = Regs[15];

            for (int i = 0; i < len; i++)
            {
                Vram[_addr ^ 1] = Vram[src ^ 1];
                src++;
                _addr = (ushort)(_addr + autoInc);
            }

            Regs[19] = 0;
            Regs[20] = 0;
        }

        private void RebuildAllPaletteColors()
        {
            for (int i = 0; i < 64; i++) UpdatePaletteColor(i);
        }

        private void UpdatePaletteColor(int idx)
        {
            ushort raw = Cram[idx];
            int r = (raw >> 1) & 0x07;
            int g = (raw >> 5) & 0x07;
            int b = (raw >> 9) & 0x07;

            _paletteNormal[idx] = 0xFF000000u | ((uint)DacLevelsNormal[r] << 16) | ((uint)DacLevelsNormal[g] << 8) | DacLevelsNormal[b];
            _paletteShadow[idx] = 0xFF000000u | ((uint)DacLevelsShadow[r] << 16) | ((uint)DacLevelsShadow[g] << 8) | DacLevelsShadow[b];
            _paletteHighlight[idx] = 0xFF000000u | ((uint)DacLevelsHighlight[r] << 16) | ((uint)DacLevelsHighlight[g] << 8) | DacLevelsHighlight[b];
        }

        public void BeginFrame()
        {
            InVBlank = false;
            VIntPending = false;
            HIntPending = false;
            _hIntCounter = Regs[10];
            ActiveWidth = IsH40 ? 320 : 256;
            ActiveHeight = IsV30 ? 240 : 224;
        }

        public void BeginScanline(int y)
        {
            _currentScanline = y;
            InHBlank = false;

            if (y < ActiveHeight)
            {
                RenderScanline(y);
            }
            else if (y == ActiveHeight)
            {
                InVBlank = true;
                _vIntStatusFlag = true;
                if (IsVIntEnabled)
                    VIntPending = true;
            }
        }

        public void EndScanline(int y)
        {
            InHBlank = true;
            if (y < ActiveHeight)
            {
                if (_hIntCounter == 0)
                {
                    _hIntCounter = Regs[10];
                    if (IsHIntEnabled) HIntPending = true;
                }
                else
                {
                    _hIntCounter--;
                }
            }
        }

        private void RenderScanline(int y)
        {
            int width = ActiveWidth;
            int rowOffset = y * MaxWidth;
            byte bgColor = (byte)(Regs[7] & 0x3F);

            if (!IsDisplayEnabled)
            {
                uint bgArgb = _paletteNormal[bgColor];
                for (int x = 0; x < width; x++) FrameBuffer[rowOffset + x] = bgArgb;
                return;
            }

            bool shMode = IsShadowHighlight;
            byte defaultSh = shMode ? (byte)0 : (byte)1;

            for (int x = 0; x < width; x++)
            {
                _lineColor[x] = bgColor;
                _lineSource[x] = 0;
                _lineSh[x] = defaultSh;
            }

            // Plane dimensions
            int hSizeCode = Regs[16] & 0x03;
            int vSizeCode = (Regs[16] >> 4) & 0x03;
            int planeW = (hSizeCode == 0) ? 32 : (hSizeCode == 1) ? 64 : 128;
            int planeH = (vSizeCode == 0) ? 32 : (vSizeCode == 1) ? 64 : 128;

            // Render Plane B then Plane A (Window overrides Plane A where active)
            RenderPlaneScanline(y, width, planeW, planeH, false, shMode);
            RenderPlaneScanline(y, width, planeW, planeH, true, shMode);
            RenderSpritesScanline(y, width, shMode);

            // Optional left-column 8px blanking (Reg 0 bit 5)
            int startX = ((Regs[0] & 0x20) != 0) ? 8 : 0;
            if (startX > 0)
            {
                uint bgArgb = _paletteNormal[bgColor];
                for (int x = 0; x < 8 && x < width; x++) FrameBuffer[rowOffset + x] = bgArgb;
            }

            // Output final pixels
            for (int x = startX; x < width; x++)
            {
                byte c = _lineColor[x];
                byte sh = _lineSh[x];
                uint argb = (sh == 1) ? _paletteNormal[c] : (sh == 0) ? _paletteShadow[c] : _paletteHighlight[c];
                FrameBuffer[rowOffset + x] = argb;
            }
        }

        private void RenderPlaneScanline(int y, int width, int planeW, int planeH, bool isPlaneA, bool shMode)
        {
            int hScrollBase = (Regs[13] & 0x3F) << 10;
            int hScrollMode = Regs[11] & 0x03;
            int hScrollOffset;
            if (hScrollMode == 0) hScrollOffset = 0;
            else if (hScrollMode == 2) hScrollOffset = (y & ~7) * 4;
            else if (hScrollMode == 3) hScrollOffset = y * 4;
            else hScrollOffset = (y & 7) * 4;

            int hAddr = (hScrollBase + hScrollOffset + (isPlaneA ? 0 : 2)) & 0xFFFF;
            int hScroll = (short)((Vram[hAddr] << 8) | Vram[hAddr + 1]);
            hScroll &= 0x03FF;

            bool per2CellVScroll = (Regs[11] & 0x04) != 0;
            int vsramBaseIdx = isPlaneA ? 0 : 1;

            int planeBase = isPlaneA ? ((Regs[2] & 0x38) << 10) : ((Regs[4] & 0x07) << 13);

            // Window setup (only for Plane A)
            int winBase = (Regs[3] & (IsH40 ? 0x3C : 0x3E)) << 10;
            int winW = IsH40 ? 64 : 32;
            int winHP = (Regs[17] & 0x1F) * 16;
            bool winRight = (Regs[17] & 0x80) != 0;
            int winVP = (Regs[18] & 0x1F) * 8;
            bool winDown = (Regs[18] & 0x80) != 0;
            bool inWinV = isPlaneA && (winDown ? (y >= winVP) : (y < winVP));

            byte loLayer = isPlaneA ? (byte)2 : (byte)1;
            byte hiLayer = isPlaneA ? (byte)5 : (byte)4;

            int maskW = planeW - 1;
            int maskH = planeH - 1;

            for (int x = 0; x < width; x++)
            {
                bool useWindow = false;
                if (isPlaneA)
                {
                    if (inWinV)
                    {
                        useWindow = true;
                    }
                    else
                    {
                        useWindow = winRight ? (x >= winHP) : (x < winHP);
                    }
                }

                ushort entry;
                int fineX;
                int fineY;

                if (useWindow)
                {
                    int tx = x >> 3;
                    int ty = y >> 3;
                    int addr = (winBase + ((ty * winW + tx) << 1)) & 0xFFFF;
                    entry = (ushort)((Vram[addr] << 8) | Vram[addr + 1]);
                    fineX = x & 7;
                    fineY = y & 7;
                }
                else
                {
                    int col = x >> 4;
                    int vsIdx = per2CellVScroll ? ((col * 2) + vsramBaseIdx) : vsramBaseIdx;
                    if (vsIdx >= 40) vsIdx = vsramBaseIdx;
                    int vScroll = Vsram[vsIdx] & 0x07FF;

                    int px = (x - hScroll) & ((planeW * 8) - 1);
                    int py = (y + vScroll) & ((planeH * 8) - 1);

                    int tx = (px >> 3) & maskW;
                    int ty = (py >> 3) & maskH;
                    int addr = (planeBase + ((ty * planeW + tx) << 1)) & 0xFFFF;
                    entry = (ushort)((Vram[addr] << 8) | Vram[addr + 1]);
                    fineX = px & 7;
                    fineY = py & 7;
                }

                bool prio = (entry & 0x8000) != 0;
                int pal = (entry >> 13) & 0x03;
                bool vFlip = (entry & 0x1000) != 0;
                bool hFlip = (entry & 0x0800) != 0;
                int tileId = entry & 0x07FF;

                int rowY = vFlip ? (7 - fineY) : fineY;
                int colX = hFlip ? (7 - fineX) : fineX;

                int tileByteAddr = ((tileId << 5) + (rowY << 2) + (colX >> 1)) & 0xFFFF;
                byte b = Vram[tileByteAddr];
                int pix = ((colX & 1) == 0) ? (b >> 4) : (b & 0x0F);

                if (shMode && prio && _lineSh[x] == 0)
                {
                    _lineSh[x] = 1;
                }

                if (pix != 0)
                {
                    byte layer = prio ? hiLayer : loLayer;
                    if (layer >= _lineSource[x])
                    {
                        _lineSource[x] = layer;
                        _lineColor[x] = (byte)((pal << 4) | pix);
                    }
                }
            }
        }

        private void RenderSpritesScanline(int y, int width, bool shMode)
        {
            int satBase = (Regs[5] & (IsH40 ? 0x7E : 0x7F)) << 9;
            int maxSprites = IsH40 ? 80 : 64;
            int maxPerLine = IsH40 ? 20 : 16;
            int maxPixels = IsH40 ? 320 : 256;

            int spritesOnLine = 0;
            int pixelsUsed = 0;
            int idx = 0;
            bool stopMasking = false;
            bool hadNonZeroX = false;

            // Track drawn sprite pixels per scanline so later sprites don't overwrite earlier sprites
            Array.Clear(_sprDrawn, 0, width);
            bool[] sprDrawn = _sprDrawn;

            for (int count = 0; count < maxSprites; count++)
            {
                int a = (satBase + idx * 8) & 0xFFFF;
                int sy = ((Vram[a] << 8) | Vram[a + 1]) & 0x03FF;
                int sizeLink = (Vram[a + 2] << 8) | Vram[a + 3];
                int hTiles = ((sizeLink >> 10) & 0x03) + 1;
                int vTiles = ((sizeLink >> 8) & 0x03) + 1;
                int link = sizeLink & 0x7F;

                int sprY = sy - 128;
                int sprH = vTiles * 8;

                if (y >= sprY && y < sprY + sprH)
                {
                    spritesOnLine++;
                    if (spritesOnLine > maxPerLine)
                    {
                        _spriteOverflow = true;
                        break;
                    }

                    int sx = ((Vram[a + 6] << 8) | Vram[a + 7]) & 0x01FF;
                    if (sx == 0 && (hadNonZeroX || count > 0))
                    {
                        stopMasking = true;
                    }
                    else if (sx != 0)
                    {
                        hadNonZeroX = true;
                    }

                    if (!stopMasking)
                    {
                        int sprX = sx - 128;
                        int sprW = hTiles * 8;

                        int attr = (Vram[a + 4] << 8) | Vram[a + 5];
                        bool prio = (attr & 0x8000) != 0;
                        int pal = (attr >> 13) & 0x03;
                        bool vFlip = (attr & 0x1000) != 0;
                        bool hFlip = (attr & 0x0800) != 0;
                        int baseTile = attr & 0x07FF;

                        int localY = y - sprY;
                        if (vFlip) localY = (sprH - 1) - localY;
                        int tileRow = localY >> 3;
                        int fineY = localY & 7;

                        for (int lx = 0; lx < sprW; lx++)
                        {
                            pixelsUsed++;
                            if (pixelsUsed > maxPixels)
                            {
                                _spriteOverflow = true;
                                break;
                            }

                            int screenX = sprX + lx;
                            if (screenX < 0 || screenX >= width) continue;

                            int srcLx = hFlip ? ((sprW - 1) - lx) : lx;
                            int tileCol = srcLx >> 3;
                            int fineX = srcLx & 7;

                            // Mega Drive sprites are stored column-major!
                            int tileId = (baseTile + tileCol * vTiles + tileRow) & 0x07FF;
                            int addr = ((tileId << 5) + (fineY << 2) + (fineX >> 1)) & 0xFFFF;
                            byte b = Vram[addr];
                            int pix = ((fineX & 1) == 0) ? (b >> 4) : (b & 0x0F);

                            if (pix != 0)
                            {
                                if (sprDrawn[screenX])
                                {
                                    _spriteCollision = true;
                                    continue;
                                }
                                sprDrawn[screenX] = true;

                                byte colorIdx = (byte)((pal << 4) | pix);
                                if (shMode && pal == 3 && (pix == 14 || pix == 15))
                                {
                                    if (pix == 14) _lineSh[screenX] = 2;
                                    else if (_lineSh[screenX] > 0) _lineSh[screenX]--;
                                    continue;
                                }

                                byte layer = prio ? (byte)6 : (byte)3;
                                if (layer > _lineSource[screenX])
                                {
                                    _lineSource[screenX] = layer;
                                    _lineColor[screenX] = colorIdx;
                                    if (shMode && prio && _lineSh[screenX] == 0) _lineSh[screenX] = 1;
                                }
                            }
                        }
                    }

                    if (pixelsUsed > maxPixels) break;
                }

                if (link == 0 || link >= maxSprites) break;
                idx = link;
            }
        }

        // =====================================================================
        // DEV INSPECTION HELPERS (Tileset, Tilemaps, Sprites, CRAM Palette)
        // =====================================================================

        public uint[] GetPaletteArgb()
        {
            uint[] copy = new uint[64];
            Array.Copy(_paletteNormal, copy, 64);
            return copy;
        }

        public void RenderTileset(uint[] outPixels, int palIndex, int tilesPerRow)
        {
            // 2048 tiles max (64KB / 32 bytes)
            int totalTiles = 2048;
            int rows = (totalTiles + tilesPerRow - 1) / tilesPerRow;
            int imgW = tilesPerRow * 8;
            int palBase = (palIndex & 3) << 4;

            for (int t = 0; t < totalTiles; t++)
            {
                int gx = (t % tilesPerRow) * 8;
                int gy = (t / tilesPerRow) * 8;
                if (gy + 8 > rows * 8) break;

                int tileAddr = t << 5;
                for (int py = 0; py < 8; py++)
                {
                    int rowBase = (gy + py) * imgW + gx;
                    int addr = tileAddr + (py << 2);
                    for (int px = 0; px < 4; px++)
                    {
                        byte b = Vram[addr + px];
                        int c0 = b >> 4;
                        int c1 = b & 0x0F;
                        outPixels[rowBase + px * 2] = (c0 == 0) ? 0xFF181820u : _paletteNormal[palBase + c0];
                        outPixels[rowBase + px * 2 + 1] = (c1 == 0) ? 0xFF181820u : _paletteNormal[palBase + c1];
                    }
                }
            }
        }

        public void RenderSingleTile(int tileId, int palIndex, uint[] out64)
        {
            tileId &= 0x07FF;
            int palBase = (palIndex & 3) << 4;
            int tileAddr = tileId << 5;
            for (int py = 0; py < 8; py++)
            {
                int addr = tileAddr + (py << 2);
                for (int px = 0; px < 4; px++)
                {
                    byte b = Vram[addr + px];
                    int c0 = b >> 4;
                    int c1 = b & 0x0F;
                    out64[py * 8 + px * 2] = (c0 == 0) ? 0xFF181820u : _paletteNormal[palBase + c0];
                    out64[py * 8 + px * 2 + 1] = (c1 == 0) ? 0xFF181820u : _paletteNormal[palBase + c1];
                }
            }
        }

        public uint[] RenderPlane(int planeKind, out int outW, out int outH)
        {
            // planeKind: 0 = Plane A, 1 = Plane B, 2 = Window
            int hSizeCode = Regs[16] & 0x03;
            int vSizeCode = (Regs[16] >> 4) & 0x03;
            int planeW = (planeKind == 2) ? (IsH40 ? 64 : 32) : ((hSizeCode == 0) ? 32 : (hSizeCode == 1) ? 64 : 128);
            int planeH = (planeKind == 2) ? 32 : ((vSizeCode == 0) ? 32 : (vSizeCode == 1) ? 64 : 128);

            // Clamp display to max 1024x1024
            outW = planeW * 8;
            outH = planeH * 8;
            uint[] pixels = new uint[outW * outH];

            int baseAddr;
            if (planeKind == 0) baseAddr = (Regs[2] & 0x38) << 10;
            else if (planeKind == 1) baseAddr = (Regs[4] & 0x07) << 13;
            else baseAddr = (Regs[3] & (IsH40 ? 0x3C : 0x3E)) << 10;

            byte bgIdx = (byte)(Regs[7] & 0x3F);
            uint bgColor = _paletteNormal[bgIdx];

            for (int ty = 0; ty < planeH; ty++)
            {
                for (int tx = 0; tx < planeW; tx++)
                {
                    int addr = (baseAddr + ((ty * planeW + tx) << 1)) & 0xFFFF;
                    ushort entry = (ushort)((Vram[addr] << 8) | Vram[addr + 1]);
                    int pal = (entry >> 13) & 0x03;
                    bool vFlip = (entry & 0x1000) != 0;
                    bool hFlip = (entry & 0x0800) != 0;
                    int tileId = entry & 0x07FF;
                    int palBase = pal << 4;

                    for (int py = 0; py < 8; py++)
                    {
                        int fy = vFlip ? (7 - py) : py;
                        int destY = ty * 8 + py;
                        for (int px = 0; px < 8; px++)
                        {
                            int fx = hFlip ? (7 - px) : px;
                            int tAddr = ((tileId << 5) + (fy << 2) + (fx >> 1)) & 0xFFFF;
                            byte b = Vram[tAddr];
                            int c = ((fx & 1) == 0) ? (b >> 4) : (b & 0x0F);
                            pixels[destY * outW + tx * 8 + px] = (c == 0) ? bgColor : _paletteNormal[palBase + c];
                        }
                    }
                }
            }
            return pixels;
        }

        public SpriteInfo[] GetSpriteInfos()
        {
            int satBase = (Regs[5] & (IsH40 ? 0x7E : 0x7F)) << 9;
            int maxSprites = IsH40 ? 80 : 64;
            SpriteInfo[] list = new SpriteInfo[maxSprites];

            for (int i = 0; i < maxSprites; i++)
            {
                int a = (satBase + i * 8) & 0xFFFF;
                int sy = ((Vram[a] << 8) | Vram[a + 1]) & 0x03FF;
                int sizeLink = (Vram[a + 2] << 8) | Vram[a + 3];
                int attr = (Vram[a + 4] << 8) | Vram[a + 5];
                int sx = ((Vram[a + 6] << 8) | Vram[a + 7]) & 0x01FF;

                SpriteInfo s = new SpriteInfo();
                s.Index = i;
                s.Y = sy - 128;
                s.X = sx - 128;
                s.WidthTiles = ((sizeLink >> 10) & 0x03) + 1;
                s.HeightTiles = ((sizeLink >> 8) & 0x03) + 1;
                s.Link = sizeLink & 0x7F;
                s.Priority = (attr & 0x8000) != 0;
                s.Palette = (attr >> 13) & 0x03;
                s.VFlip = (attr & 0x1000) != 0;
                s.HFlip = (attr & 0x0800) != 0;
                s.TileIndex = attr & 0x07FF;
                list[i] = s;
            }
            return list;
        }

        public uint[] RenderSpritePreview(int satIndex, out int outW, out int outH)
        {
            SpriteInfo[] infos = GetSpriteInfos();
            if (satIndex < 0 || satIndex >= infos.Length)
            {
                outW = 8; outH = 8;
                return new uint[64];
            }
            SpriteInfo s = infos[satIndex];
            outW = s.WidthTiles * 8;
            outH = s.HeightTiles * 8;
            uint[] pixels = new uint[outW * outH];
            int palBase = s.Palette << 4;

            for (int ty = 0; ty < s.HeightTiles; ty++)
            {
                for (int tx = 0; tx < s.WidthTiles; tx++)
                {
                    int tileId = (s.TileIndex + tx * s.HeightTiles + ty) & 0x07FF;
                    for (int py = 0; py < 8; py++)
                    {
                        for (int px = 0; px < 8; px++)
                        {
                            int tAddr = ((tileId << 5) + (py << 2) + (px >> 1)) & 0xFFFF;
                            byte b = Vram[tAddr];
                            int c = ((px & 1) == 0) ? (b >> 4) : (b & 0x0F);

                            int dstX = s.HFlip ? (outW - 1 - (tx * 8 + px)) : (tx * 8 + px);
                            int dstY = s.VFlip ? (outH - 1 - (ty * 8 + py)) : (ty * 8 + py);
                            pixels[dstY * outW + dstX] = (c == 0) ? 0xFF202028u : _paletteNormal[palBase + c];
                        }
                    }
                }
            }
            return pixels;
        }
    }
}
