using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;

namespace Psmd.Core
{
    public class Cpu68kSnapshot
    {
        public uint[] D;
        public uint[] A;
        public uint PC;
        public ushort SR;
        public uint USP;
        public uint SSP;
        public bool Stopped;
        public ulong FrameCount;
        public ulong CycleCount;
    }

    public class CpuZ80Snapshot
    {
        public ushort AF, BC, DE, HL, IX, IY, SP, PC;
        public bool IFF1, Halted, BusRequested, ResetHeld;
    }

    public class MegaDriveSystem : IDisposable
    {
        public readonly Vdp Vdp;
        public readonly Ym2612 Ym;
        public readonly Sn76489 Psg;
        public readonly Bus Bus;
        public readonly Cpu68k Cpu68k;
        public readonly CpuZ80 CpuZ80;
        public readonly WaveOutAudio Audio;
        public readonly MusicVisPipeServer MusicVisPipe;

        public RomInfo CurrentRomInfo { get; private set; }
        public volatile bool RomLoaded = false;
        public volatile bool Paused = false;
        public volatile bool AudioEnabled = true;
        public volatile int SvpCyclesPerScanline = 800;

        public readonly HashSet<uint> Breakpoints = new HashSet<uint>();
        public bool HitBreakpoint { get; private set; }
        public uint LastBreakpointAddr { get; private set; }

        public ulong FrameCount { get; private set; }
        public ulong CycleCount { get; private set; }

        private int _currentScanline = 0;
        private double _scanlineCycleAcc = 0.0;
        private double _audioCycleAcc = 0.0;
        private double _z80CycleAcc = 0.0;
        private bool _vIntTriggeredThisLine = false;
        private bool _hIntTriggeredThisLine = false;
        private bool _z80VIntActive = false;
        private bool _lineStarted = false;

        private readonly object _emuLock = new object();
        private Thread _emuThread;
        private volatile bool _threadRunning = false;

        // NTSC: 262 lines, 488 68K cycles/line (~7.67 MHz / 60 Hz = 127856 cycles/frame)
        // PAL:  313 lines, 488 68K cycles/line (~7.60 MHz / 50 Hz = 152744 cycles/frame)
        private const double CyclesPerScanline = 488.0;
        private const double CyclesPerAudioSampleNtsc = (262.0 * CyclesPerScanline) / (44100.0 / 60.0); // ~173.92
        private const double CyclesPerAudioSamplePal = (313.0 * CyclesPerScanline) / (44100.0 / 50.0);  // ~173.16
        private readonly int[] _rowBuf = new int[320];

        [DllImport("winmm.dll")]
        private static extern uint timeBeginPeriod(uint uPeriod);

        [DllImport("winmm.dll")]
        private static extern uint timeEndPeriod(uint uPeriod);

        public MegaDriveSystem()
        {
            try { timeBeginPeriod(1); } catch { }
            Vdp = new Vdp();
            Ym = new Ym2612();
            Psg = new Sn76489();
            Bus = new Bus(Vdp, Ym, Psg);
            Cpu68k = new Cpu68k(Bus);
            CpuZ80 = new CpuZ80(Bus);
            Bus.Z80 = CpuZ80;
            Audio = new WaveOutAudio();
            MusicVisPipe = new MusicVisPipeServer();
        }

        public void LoadBuiltInDemo()
        {
            lock (_emuLock)
            {
                byte[] data = BuiltInDemoRom.Build();
                RomInfo info = RomLoader.ParseHeader(data, "", false);
                info.FileName = "[Demo] PSMD Stereo & VDP Test";
                ApplyRomInternal(data, info);
            }
        }

        public void LoadRomFile(string path)
        {
            byte[] data;
            RomInfo info;
            data = RomLoader.LoadRom(path, out info);
            lock (_emuLock)
            {
                ApplyRomInternal(data, info);
            }
        }

        private void ApplyRomInternal(byte[] data, RomInfo info)
        {
            CurrentRomInfo = info;
            RomLoaded = true;
            bool pal = (info != null && info.IsPalPreferred);
            bool jap = (info != null && info.IsJapanesePreferred);
            Vdp.IsPal = pal;
            Bus.IsPal = pal;
            Bus.IsJapanese = jap;
            Ym.IsPal = pal;
            Psg.IsPal = pal;
            Bus.LoadRom(data, info);
            ResetInternal();
        }

        public void SetRegion(bool pal, bool japanese)
        {
            lock (_emuLock)
            {
                Vdp.IsPal = pal;
                Bus.IsPal = pal;
                Ym.IsPal = pal;
                Psg.IsPal = pal;
                Bus.IsJapanese = japanese;
            }
        }

        public void Reset()
        {
            lock (_emuLock)
            {
                ResetInternal();
            }
        }

        private void ResetInternal()
        {
            Audio.ResetPlayback();
            Vdp.Reset();
            Ym.Reset();
            Psg.Reset();
            Bus.Reset();
            Cpu68k.Reset();
            CpuZ80.Reset();
            FrameCount = 0;
            CycleCount = 0;
            _currentScanline = 0;
            _scanlineCycleAcc = 0.0;
            _audioCycleAcc = 0.0;
            _z80CycleAcc = 0.0;
            _vIntTriggeredThisLine = false;
            _hIntTriggeredThisLine = false;
            _z80VIntActive = false;
            HitBreakpoint = false;
            Vdp.BeginFrame();
            Vdp.BeginScanline(0);
            _lineStarted = true;
        }

        public void SetPad1Buttons(PadButtons buttons, bool sixButton)
        {
            Bus.Pad1.Buttons = buttons;
            Bus.Pad1.SixButtonMode = sixButton;
        }

        public void StartRealtimeLoop()
        {
            if (_threadRunning) return;
            _threadRunning = true;
            _emuThread = new Thread(RealtimeWorker);
            _emuThread.IsBackground = true;
            _emuThread.Name = "PSMD-EmuAudio";
            _emuThread.Priority = ThreadPriority.AboveNormal;
            _emuThread.Start();
        }

        public void StopRealtimeLoop()
        {
            _threadRunning = false;
            if (_emuThread != null && _emuThread.IsAlive)
            {
                try { _emuThread.Join(500); } catch { }
            }
            _emuThread = null;
        }

        private void RealtimeWorker()
        {
            Stopwatch sw = Stopwatch.StartNew();
            double nextFrameSec = sw.Elapsed.TotalSeconds;

            while (_threadRunning)
            {
                if (!RomLoaded || Paused)
                {
                    nextFrameSec = sw.Elapsed.TotalSeconds;
                    Thread.Sleep(8);
                    continue;
                }

                double targetFps = Vdp.IsPal ? 50.0 : 60.0;
                double framePeriod = 1.0 / targetFps;

                if (AudioEnabled && Audio.IsOpen)
                {
                    int queued = Audio.GetQueuedBufferCount();
                    if (queued >= 7)
                    {
                        Thread.Sleep(2);
                        nextFrameSec = sw.Elapsed.TotalSeconds;
                        continue;
                    }
                    if (queued <= 2)
                    {
                        nextFrameSec = sw.Elapsed.TotalSeconds;
                    }
                    else if (queued == 3)
                    {
                        framePeriod *= 0.994;
                    }
                    else if (queued >= 6)
                    {
                        framePeriod *= 1.006;
                    }
                }

                double now = sw.Elapsed.TotalSeconds;
                double remain = nextFrameSec - now;
                if (remain > 0.002)
                {
                    int sleepMs = (int)((remain - 0.001) * 1000.0);
                    if (sleepMs > 0) Thread.Sleep(sleepMs);
                    continue;
                }

                while (sw.Elapsed.TotalSeconds < nextFrameSec)
                {
                    if (!_threadRunning || Paused) break;
                    Thread.SpinWait(60);
                }

                if (!_threadRunning || Paused) continue;

                lock (_emuLock)
                {
                    if (RomLoaded && !Paused)
                    {
                        RunFrameInternal();
                    }
                }

                nextFrameSec += framePeriod;
                double after = sw.Elapsed.TotalSeconds;
                if (after - nextFrameSec > framePeriod * 2.0)
                {
                    nextFrameSec = after;
                }
            }
        }

        public void RunFrame()
        {
            lock (_emuLock)
            {
                RunFrameInternal();
            }
        }

        private void RunFrameInternal()
        {
            if (!RomLoaded || Paused) return;

            HitBreakpoint = false;
            int totalLines = Vdp.IsPal ? 313 : 262;
            double cyclesPerSample = Vdp.IsPal ? CyclesPerAudioSamplePal : CyclesPerAudioSampleNtsc;
            int startLine = _currentScanline;

            for (int l = startLine; l < totalLines; l++)
            {
                _currentScanline = l;
                if (!_lineStarted)
                {
                    _lineStarted = true;
                    Vdp.BeginScanline(l);
                    if (l == Vdp.ActiveHeight)
                    {
                        _z80VIntActive = true;
                        if (Vdp.VIntPending && !_vIntTriggeredThisLine)
                        {
                            _vIntTriggeredThisLine = true;
                            Cpu68k.InterruptLevel = 6;
                        }
                    }
                }

                while (_scanlineCycleAcc < CyclesPerScanline)
                {
                    if (Breakpoints.Count > 0 && Breakpoints.Contains(Cpu68k.PC & 0x00FFFFFFu))
                    {
                        Paused = true;
                        HitBreakpoint = true;
                        LastBreakpointAddr = Cpu68k.PC & 0x00FFFFFFu;
                        return;
                    }

                    // Active display portion vs HBlank
                    if (_scanlineCycleAcc >= 380.0 && !_hIntTriggeredThisLine)
                    {
                        TriggerEndScanline(l);
                    }

                    Vdp.SetScanlineProgress(_scanlineCycleAcc / CyclesPerScanline);

                    // Let Z80 acknowledge VBlank /INT before 68K ISR can assert BUSREQ
                    if (_z80VIntActive && !Bus.Z80ResetHeld && !Bus.Z80BusRequested)
                    {
                        int zIntCyc = CpuZ80.TriggerInterrupt();
                        if (zIntCyc > 0)
                        {
                            _z80VIntActive = false;
                            _z80CycleAcc -= zIntCyc;
                        }
                    }

                    int cyc = Cpu68k.Step();
                    if (cyc < 4) cyc = 4;

                    CycleCount += (ulong)cyc;
                    _scanlineCycleAcc += cyc;
                    _audioCycleAcc += cyc;
                    _z80CycleAcc += (cyc * 3579545.0) / 7670453.0;

                    Ym.AdvanceTimers(cyc);

                    // Run Z80 proportionally, holding /INT active across scanline ActiveHeight until acknowledged
                    if (!Bus.Z80ResetHeld && !Bus.Z80BusRequested)
                    {
                        if (_z80VIntActive)
                        {
                            int zIntCyc = CpuZ80.TriggerInterrupt();
                            if (zIntCyc > 0)
                            {
                                _z80VIntActive = false;
                                _z80CycleAcc -= zIntCyc;
                            }
                        }
                        while (_z80CycleAcc >= 4.0)
                        {
                            int zCyc = CpuZ80.Step();
                            if (zCyc < 4) zCyc = 4;
                            _z80CycleAcc -= zCyc;
                            if (_z80VIntActive)
                            {
                                int zIntCyc = CpuZ80.TriggerInterrupt();
                                if (zIntCyc > 0)
                                {
                                    _z80VIntActive = false;
                                    _z80CycleAcc -= zIntCyc;
                                }
                            }
                        }
                    }
                    else
                    {
                        _z80CycleAcc = 0.0;
                    }

                    // Generate audio samples
                    while (_audioCycleAcc >= cyclesPerSample)
                    {
                        _audioCycleAcc -= cyclesPerSample;
                        double ymL, ymR, psgL, psgR;
                        Ym.StepSample(out ymL, out ymR);
                        Psg.StepSample(out psgL, out psgR);
                        if (AudioEnabled)
                        {
                            Audio.PushSample(ymL + psgL, ymR + psgR);
                        }
                    }
                }

                if (!_hIntTriggeredThisLine)
                {
                    TriggerEndScanline(l);
                }

                _scanlineCycleAcc -= CyclesPerScanline;
                if (Bus.Svp.Active)
                {
                    int svpCyc = SvpCyclesPerScanline;
                    if (svpCyc < 100) svpCyc = 100;
                    else if (svpCyc > 4000) svpCyc = 4000;
                    Bus.Svp.Run(svpCyc);
                }
                _vIntTriggeredThisLine = false;
                _hIntTriggeredThisLine = false;
                if (l == Vdp.ActiveHeight) _z80VIntActive = false;
                _lineStarted = false;
            }

            _currentScanline = 0;
            FrameCount++;
            if (Bus.Svp.Active) Bus.Svp.EndFrame();
            Bus.Pad1.TickFrame();
            Bus.Pad2.TickFrame();
            Vdp.BeginFrame();
            MusicVisPipe.PublishFrame(Ym, Psg, Audio, Vdp.IsPal, RomLoaded, Paused);
        }

        private void TriggerEndScanline(int line)
        {
            _hIntTriggeredThisLine = true;
            Vdp.EndScanline(line);
            if (Vdp.HIntPending)
            {
                Vdp.HIntPending = false;
                Cpu68k.InterruptLevel = 4;
            }
        }

        public void StepInstruction()
        {
            lock (_emuLock)
            {
                if (!RomLoaded) return;
                HitBreakpoint = false;

                int cyc = Cpu68k.Step();
                if (cyc < 4) cyc = 4;
                CycleCount += (ulong)cyc;
                _scanlineCycleAcc += cyc;
                Ym.AdvanceTimers(cyc);

                while (_scanlineCycleAcc >= CyclesPerScanline)
                {
                    _scanlineCycleAcc -= CyclesPerScanline;
                    Vdp.EndScanline(_currentScanline);
                    _currentScanline++;
                    int totalLines = Vdp.IsPal ? 313 : 262;
                    if (_currentScanline >= totalLines)
                    {
                        _currentScanline = 0;
                        FrameCount++;
                        Vdp.BeginFrame();
                    }
                    Vdp.BeginScanline(_currentScanline);
                    if (_currentScanline == Vdp.ActiveHeight && Vdp.VIntPending)
                    {
                        Cpu68k.InterruptLevel = 6;
                    }
                }
            }
        }

        public void StepFrameEvenIfPaused()
        {
            lock (_emuLock)
            {
                bool prev = Paused;
                Paused = false;
                RunFrameInternal();
                Paused = prev;
            }
        }

        // =====================================================================
        // Fast Bitmap Rendering for WinForms (Main Screen + Dev Forms)
        // =====================================================================

        public void CopyFrameToBitmap(Bitmap bmp, bool scanlines)
        {
            if (bmp == null) return;
            lock (_emuLock)
            {
                int w = Vdp.ActiveWidth;
                int h = Vdp.ActiveHeight;
                if (bmp.Width != w || bmp.Height != h) return;

                BitmapData bd = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
                try
                {
                    int strideInts = bd.Stride / 4;
                    int[] rowBuf = _rowBuf;
                    uint[] src = Vdp.FrameBuffer;

                    for (int y = 0; y < h; y++)
                    {
                        int srcOff = y * Vdp.MaxWidth;
                        if (scanlines && (y & 1) == 1)
                        {
                            for (int x = 0; x < w; x++)
                            {
                                uint c = src[srcOff + x];
                                // Darken odd lines by ~35% for CRT scanline feel
                                uint r = ((c >> 16) & 0xFF) * 2 / 3;
                                uint g = ((c >> 8) & 0xFF) * 2 / 3;
                                uint b = (c & 0xFF) * 2 / 3;
                                rowBuf[x] = unchecked((int)(0xFF000000u | (r << 16) | (g << 8) | b));
                            }
                        }
                        else
                        {
                            for (int x = 0; x < w; x++)
                                rowBuf[x] = unchecked((int)src[srcOff + x]);
                        }
                        Marshal.Copy(rowBuf, 0, IntPtr.Add(bd.Scan0, y * bd.Stride), w);
                    }
                }
                finally
                {
                    bmp.UnlockBits(bd);
                }
            }
        }

        public static void CopyArgbArrayToBitmap(uint[] pixels, int w, int h, Bitmap bmp)
        {
            if (bmp == null || pixels == null || bmp.Width != w || bmp.Height != h) return;
            BitmapData bd = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            try
            {
                int[] row = new int[w];
                for (int y = 0; y < h; y++)
                {
                    int off = y * w;
                    for (int x = 0; x < w; x++) row[x] = unchecked((int)pixels[off + x]);
                    Marshal.Copy(row, 0, IntPtr.Add(bd.Scan0, y * bd.Stride), w);
                }
            }
            finally
            {
                bmp.UnlockBits(bd);
            }
        }

        public void RenderTilesetToBitmap(Bitmap bmp, int palIndex, int tilesPerRow)
        {
            int rows = (2048 + tilesPerRow - 1) / tilesPerRow;
            int w = tilesPerRow * 8;
            int h = rows * 8;
            uint[] pix = new uint[w * h];
            Vdp.RenderTileset(pix, palIndex, tilesPerRow);
            CopyArgbArrayToBitmap(pix, w, h, bmp);
        }

        public void RenderSingleTileToBitmap(Bitmap bmp, int tileId, int palIndex)
        {
            uint[] pix = new uint[64];
            Vdp.RenderSingleTile(tileId, palIndex, pix);
            CopyArgbArrayToBitmap(pix, 8, 8, bmp);
        }

        public Bitmap RenderPlaneToNewBitmap(int planeKind)
        {
            int w, h;
            uint[] pix = Vdp.RenderPlane(planeKind, out w, out h);
            Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
            CopyArgbArrayToBitmap(pix, w, h, bmp);
            return bmp;
        }

        public Bitmap RenderSpriteToNewBitmap(int satIndex)
        {
            int w, h;
            uint[] pix = Vdp.RenderSpritePreview(satIndex, out w, out h);
            Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
            CopyArgbArrayToBitmap(pix, w, h, bmp);
            return bmp;
        }

        // =====================================================================
        // Dev Audio, CPU & Memory Snapshots
        // =====================================================================

        public YmChannelStatus[] GetYmStatuses()
        {
            YmChannelStatus[] arr = new YmChannelStatus[6];
            for (int i = 0; i < 6; i++) arr[i] = Ym.GetChannelStatus(i);
            return arr;
        }

        public PsgChannelStatus[] GetPsgStatuses()
        {
            PsgChannelStatus[] arr = new PsgChannelStatus[4];
            for (int i = 0; i < 4; i++) arr[i] = Psg.GetChannelStatus(i);
            return arr;
        }

        public Bitmap RenderSvpDramBitmap(int mode, int wordOffset, int widthTiles, int heightTiles, int palRow)
        {
            int w, h;
            uint[] pix = Bus.Svp.RenderDramPreview(mode, wordOffset, widthTiles, heightTiles, Vdp.Cram, palRow, out w, out h);
            Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
            CopyArgbArrayToBitmap(pix, w, h, bmp);
            return bmp;
        }

        public Cpu68kSnapshot GetCpu68kSnapshot()
        {
            Cpu68kSnapshot s = new Cpu68kSnapshot();
            s.D = (uint[])Cpu68k.D.Clone();
            s.A = (uint[])Cpu68k.A.Clone();
            s.PC = Cpu68k.PC;
            s.SR = Cpu68k.SR;
            s.USP = Cpu68k.USP;
            s.SSP = Cpu68k.SSP;
            s.Stopped = Cpu68k.Stopped;
            s.FrameCount = FrameCount;
            s.CycleCount = CycleCount;
            return s;
        }

        public CpuZ80Snapshot GetCpuZ80Snapshot()
        {
            CpuZ80Snapshot s = new CpuZ80Snapshot();
            s.AF = CpuZ80.AF; s.BC = CpuZ80.BC; s.DE = CpuZ80.DE; s.HL = CpuZ80.HL;
            s.IX = CpuZ80.IX; s.IY = CpuZ80.IY; s.SP = CpuZ80.SP; s.PC = CpuZ80.PC;
            s.IFF1 = CpuZ80.IFF1; s.Halted = CpuZ80.Halted;
            s.BusRequested = Bus.Z80BusRequested;
            s.ResetHeld = Bus.Z80ResetHeld;
            return s;
        }

        public List<DisasmLine> GetDisassembly(uint startAddr, int count)
        {
            return Disassembler68k.DisassembleRange(startAddr, count, Bus);
        }

        public byte[] GetMemorySlice(string region, uint offset, int length)
        {
            int max = Bus.GetRegionSize(region);
            byte[] res = new byte[length];
            for (int i = 0; i < length; i++)
            {
                uint addr = offset + (uint)i;
                res[i] = (addr < (uint)max) ? Bus.ReadRegionByte(region, addr) : (byte)0;
            }
            return res;
        }

        public void Dispose()
        {
            StopRealtimeLoop();
            MusicVisPipe.Dispose();
            Audio.Dispose();
            try { timeEndPeriod(1); } catch { }
        }
    }
}
