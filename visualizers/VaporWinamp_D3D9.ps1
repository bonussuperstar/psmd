<#
.SYNOPSIS
PSMD External Music Visualizer - VaporWinamp_D3D9
Self-contained PowerShell + C# (Direct3D 9 COM vtable) visualizer combining
classic Winamp plugin aesthetics (MilkDrop / Geiss / AVS / LED Peak Spectrum)
with Vaporwave visuals, connected to the Psmd_MusicVis Named Pipe.

Controls:
  Space / M : Cycle preset (VAPORWAVE SUN / MILKDROP PLASMA / WINAMP AVS)
  F / F11   : Toggle borderless fullscreen
  H         : Show / hide HUD (PIPE OK / DEMO, preset, YM L/R & PSG levels)
  D         : Toggle manual DEMO mode
  Esc       : Close cleanly and dispose D3D9 + pipe reader
#>

$ErrorActionPreference = 'Stop'

# Ensure STA thread for WinForms
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    $psExe = (Get-Process -Id $PID).Path
    if ([string]::IsNullOrEmpty($psExe)) { $psExe = 'powershell.exe' }
    & $psExe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $MyInvocation.MyCommand.Path
    exit $LASTEXITCODE
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$csharpSource = @'
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace Psmd.Visualizers
{
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct VwVertex
    {
        public float X;
        public float Y;
        public float Z;
        public float Rhw;
        public uint Color;
    }

    public sealed class VwChannelState
    {
        public float FreqHz;
        public ushort Period;
        public byte Volume;
        public byte Active;
        public byte Trigger;
        public byte VolL;
        public byte VolR;
        public byte Pan;
        public byte Algo;
        public byte Feedback;
        public byte Flags;
        public byte Extra;
        public byte NoiseMode;
    }

    public sealed class VwSnapshot
    {
        public bool Connected;
        public bool ShutdownRequested;
        public uint FrameCounter;
        public byte GlobalFlags;
        public byte MasterVolume;
        public ushort ActiveMask;
        public byte YmLfoFreq;
        public byte YmDacSample;
        public byte PsgNoiseCtrl;
        public byte YmPeakL;
        public byte YmPeakR;
        public byte PsgPeak;
        public ushort TriggerMask;
        public ushort MuteMask;
        public readonly VwChannelState[] Ym = new VwChannelState[6];
        public readonly VwChannelState[] Psg = new VwChannelState[4];

        public VwSnapshot()
        {
            for (int i = 0; i < 6; i++) Ym[i] = new VwChannelState();
            for (int i = 0; i < 4; i++) Psg[i] = new VwChannelState();
        }
    }

    public sealed class VwPipeReader : IDisposable
    {
        public const string PipeName = "Psmd_MusicVis";
        public const int PacketSize = 256;

        public readonly object SyncRoot = new object();
        public readonly VwSnapshot State = new VwSnapshot();
        public Action OnShutdown;

        private Thread _thread;
        private volatile bool _running;
        private NamedPipeClientStream _pipe;
        private readonly byte[] _buf = new byte[PacketSize];

        public void Start()
        {
            if (_running) return;
            _running = true;
            _thread = new Thread(ReadLoop);
            _thread.IsBackground = true;
            _thread.Name = "PsmdVaporWinampReader";
            _thread.Start();
        }

        private void ReadLoop()
        {
            while (_running)
            {
                NamedPipeClientStream client = null;
                try
                {
                    client = new NamedPipeClientStream(".", PipeName, PipeDirection.In, PipeOptions.None);
                    _pipe = client;
                    client.Connect(250);

                    lock (SyncRoot)
                    {
                        State.Connected = true;
                    }

                    while (_running && client.IsConnected)
                    {
                        int offset = 0;
                        while (offset < PacketSize && _running)
                        {
                            int n = client.Read(_buf, offset, PacketSize - offset);
                            if (n <= 0) throw new EndOfStreamException("Pipe closed");
                            offset += n;
                        }

                        if (!_running) break;

                        if (_buf[0] != (byte)'P' || _buf[1] != (byte)'S' || _buf[2] != (byte)'M' || _buf[3] != (byte)'D')
                            continue;
                        if (ReadUInt32LE(_buf, 0x04) != 1u)
                            continue;

                        byte gFlags = _buf[0x0C];
                        if ((gFlags & 0x80) != 0)
                        {
                            lock (SyncRoot)
                            {
                                State.Connected = false;
                                State.GlobalFlags = gFlags;
                                State.ShutdownRequested = true;
                            }
                            _running = false;
                            Action cb = OnShutdown;
                            if (cb != null)
                            {
                                try { cb(); } catch { }
                            }
                            return;
                        }

                        lock (SyncRoot)
                        {
                            State.Connected = true;
                            State.FrameCounter = ReadUInt32LE(_buf, 0x08);
                            State.GlobalFlags = gFlags;
                            State.MasterVolume = _buf[0x0D];
                            State.ActiveMask = ReadUInt16LE(_buf, 0x0E);
                            State.YmLfoFreq = _buf[0x10];
                            State.YmDacSample = _buf[0x11];
                            State.PsgNoiseCtrl = _buf[0x12];
                            State.YmPeakL = _buf[0x14];
                            State.YmPeakR = _buf[0x15];
                            State.PsgPeak = _buf[0x16];
                            State.TriggerMask = ReadUInt16LE(_buf, 0x18);
                            State.MuteMask = ReadUInt16LE(_buf, 0x1A);

                            for (int i = 0; i < 6; i++)
                            {
                                int off = 0x20 + i * 16;
                                VwChannelState ch = State.Ym[i];
                                ch.FreqHz = BitConverter.ToSingle(_buf, off + 0x00);
                                ch.Period = ReadUInt16LE(_buf, off + 0x04);
                                ch.Volume = _buf[off + 0x06];
                                ch.Active = _buf[off + 0x07];
                                if (_buf[off + 0x08] != 0) ch.Trigger = 1;
                                ch.VolL = _buf[off + 0x09];
                                ch.VolR = _buf[off + 0x0A];
                                ch.Pan = _buf[off + 0x0B];
                                ch.Algo = _buf[off + 0x0C];
                                ch.Feedback = _buf[off + 0x0D];
                                ch.Flags = _buf[off + 0x0E];
                            }

                            for (int j = 0; j < 4; j++)
                            {
                                int off = 0x80 + j * 16;
                                VwChannelState ch = State.Psg[j];
                                ch.FreqHz = BitConverter.ToSingle(_buf, off + 0x00);
                                ch.Period = ReadUInt16LE(_buf, off + 0x04);
                                ch.Volume = _buf[off + 0x06];
                                ch.Active = _buf[off + 0x07];
                                if (_buf[off + 0x08] != 0) ch.Trigger = 1;
                                ch.Extra = _buf[off + 0x09];
                                ch.NoiseMode = _buf[off + 0x0A];
                                ch.Flags = _buf[off + 0x0B];
                                ch.VolL = ch.Volume;
                                ch.VolR = ch.Volume;
                            }
                        }
                    }
                }
                catch
                {
                    // Retry after ~250ms
                }
                finally
                {
                    lock (SyncRoot) { State.Connected = false; }
                    _pipe = null;
                    if (client != null)
                    {
                        try { client.Dispose(); } catch { }
                    }
                }

                if (_running) Thread.Sleep(250);
            }
        }

        private static ushort ReadUInt16LE(byte[] b, int o)
        {
            return (ushort)(b[o] | (b[o + 1] << 8));
        }

        private static uint ReadUInt32LE(byte[] b, int o)
        {
            return (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24));
        }

        public void Dispose()
        {
            _running = false;
            NamedPipeClientStream p = _pipe;
            if (p != null)
            {
                try { p.Dispose(); } catch { }
            }
            Thread t = _thread;
            if (t != null && t.IsAlive && Thread.CurrentThread != t)
            {
                try { t.Join(300); } catch { }
            }
        }
    }

    internal sealed class VwD3D9 : IDisposable
    {
        private const uint D3D_SDK_VERSION = 32;
        private const uint D3DDEVTYPE_HAL = 1;
        private const uint D3DCREATE_SOFTWARE_VERTEXPROCESSING = 0x20;
        private const uint D3DCREATE_HARDWARE_VERTEXPROCESSING = 0x40;
        private const uint D3DFMT_X8R8G8B8 = 22;
        private const uint D3DSWAPEFFECT_COPY = 3;
        private const uint D3DPRESENT_INTERVAL_ONE = 1;
        private const uint D3DCLEAR_TARGET = 1;

        private const uint D3DPT_LINELIST = 2;
        private const uint D3DPT_TRIANGLELIST = 4;
        private const uint FVF_RHW_COLOR = 0x004 | 0x040;

        private const uint D3DRS_ZENABLE = 7;
        private const uint D3DRS_LIGHTING = 137;
        private const uint D3DRS_CULLMODE = 22;
        private const uint D3DRS_ALPHABLENDENABLE = 27;
        private const uint D3DRS_SRCBLEND = 19;
        private const uint D3DRS_DESTBLEND = 20;
        private const uint D3DRS_ANTIALIASEDLINEENABLE = 176;

        private const uint D3DBLEND_SRCALPHA = 5;
        private const uint D3DBLEND_INVSRCALPHA = 6;
        private const uint D3DBLEND_ONE = 2;
        private const uint D3DCULL_NONE = 1;

        [StructLayout(LayoutKind.Sequential)]
        private struct D3DPRESENT_PARAMETERS
        {
            public uint BackBufferWidth;
            public uint BackBufferHeight;
            public uint BackBufferFormat;
            public uint BackBufferCount;
            public uint MultiSampleType;
            public uint MultiSampleQuality;
            public uint SwapEffect;
            public IntPtr hDeviceWindow;
            public int Windowed;
            public int EnableAutoDepthStencil;
            public uint AutoDepthStencilFormat;
            public uint Flags;
            public uint FullScreen_RefreshRateInHz;
            public uint PresentationInterval;
        }

        [DllImport("d3d9.dll")]
        private static extern IntPtr Direct3DCreate9(uint sdkVersion);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate uint ReleaseDel(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int CreateDeviceDel(IntPtr self, uint adapter, uint devType, IntPtr hFocus, uint behaviorFlags, ref D3DPRESENT_PARAMETERS pp, out IntPtr device);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int TestCoopLevelDel(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ResetDel(IntPtr self, ref D3DPRESENT_PARAMETERS pp);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int PresentDel(IntPtr self, IntPtr src, IntPtr dst, IntPtr wndOverride, IntPtr dirty);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SimpleDel(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ClearDel(IntPtr self, uint count, IntPtr rects, uint flags, uint color, float z, uint stencil);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetRenderStateDel(IntPtr self, uint state, uint value);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetFvfDel(IntPtr self, uint fvf);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int DrawPrimUpDel(IntPtr self, uint primType, uint primCount, IntPtr dataPtr, uint stride);

        private IntPtr _d3d;
        private IntPtr _dev;
        private ReleaseDel _d3dRelease;
        private ReleaseDel _devRelease;
        private TestCoopLevelDel _testCoop;
        private ResetDel _reset;
        private PresentDel _present;
        private SimpleDel _beginScene;
        private SimpleDel _endScene;
        private ClearDel _clear;
        private SetRenderStateDel _setRs;
        private SetFvfDel _setFvf;
        private DrawPrimUpDel _drawPrimUp;
        private D3DPRESENT_PARAMETERS _pp;
        private readonly uint _vertexStride;

        public int Width { get; private set; }
        public int Height { get; private set; }

        public VwD3D9(IntPtr hwnd, int width, int height)
        {
            _vertexStride = (uint)Marshal.SizeOf(typeof(VwVertex));
            Width = Math.Max(64, width);
            Height = Math.Max(64, height);

            _d3d = Direct3DCreate9(D3D_SDK_VERSION);
            if (_d3d == IntPtr.Zero)
                throw new InvalidOperationException("Direct3DCreate9 failed.");

            _d3dRelease = GetVtbl<ReleaseDel>(_d3d, 2);
            CreateDeviceDel createDev = GetVtbl<CreateDeviceDel>(_d3d, 16);

            _pp = new D3DPRESENT_PARAMETERS();
            _pp.BackBufferWidth = (uint)Width;
            _pp.BackBufferHeight = (uint)Height;
            _pp.BackBufferFormat = D3DFMT_X8R8G8B8;
            _pp.BackBufferCount = 1;
            _pp.SwapEffect = D3DSWAPEFFECT_COPY;
            _pp.hDeviceWindow = hwnd;
            _pp.Windowed = 1;
            _pp.PresentationInterval = D3DPRESENT_INTERVAL_ONE;

            int hr = createDev(_d3d, 0, D3DDEVTYPE_HAL, hwnd, D3DCREATE_HARDWARE_VERTEXPROCESSING, ref _pp, out _dev);
            if (hr < 0 || _dev == IntPtr.Zero)
                hr = createDev(_d3d, 0, D3DDEVTYPE_HAL, hwnd, D3DCREATE_SOFTWARE_VERTEXPROCESSING, ref _pp, out _dev);
            if (hr < 0 || _dev == IntPtr.Zero)
            {
                Dispose();
                throw new InvalidOperationException(string.Format("CreateDevice failed: 0x{0:X8}", hr));
            }

            _devRelease = GetVtbl<ReleaseDel>(_dev, 2);
            _testCoop = GetVtbl<TestCoopLevelDel>(_dev, 3);
            _reset = GetVtbl<ResetDel>(_dev, 16);
            _present = GetVtbl<PresentDel>(_dev, 17);
            _beginScene = GetVtbl<SimpleDel>(_dev, 41);
            _endScene = GetVtbl<SimpleDel>(_dev, 42);
            _clear = GetVtbl<ClearDel>(_dev, 43);
            _setRs = GetVtbl<SetRenderStateDel>(_dev, 57);
            _drawPrimUp = GetVtbl<DrawPrimUpDel>(_dev, 83);
            _setFvf = GetVtbl<SetFvfDel>(_dev, 89);

            ApplyStates();
            Clear(0xFF0B0418);
        }

        private static T GetVtbl<T>(IntPtr comPtr, int index) where T : class
        {
            IntPtr vtbl = Marshal.ReadIntPtr(comPtr);
            IntPtr fn = Marshal.ReadIntPtr(vtbl, index * IntPtr.Size);
            return Marshal.GetDelegateForFunctionPointer(fn, typeof(T)) as T;
        }

        private void ApplyStates()
        {
            _setRs(_dev, D3DRS_ZENABLE, 0);
            _setRs(_dev, D3DRS_LIGHTING, 0);
            _setRs(_dev, D3DRS_CULLMODE, D3DCULL_NONE);
            _setRs(_dev, D3DRS_ALPHABLENDENABLE, 1);
            _setRs(_dev, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
            _setRs(_dev, D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
            _setRs(_dev, D3DRS_ANTIALIASEDLINEENABLE, 1);
            _setFvf(_dev, FVF_RHW_COLOR);
        }

        public bool Resize(int width, int height)
        {
            if (_dev == IntPtr.Zero) return false;
            int w = Math.Max(64, width);
            int h = Math.Max(64, height);
            if (w == Width && h == Height) return true;
            Width = w;
            Height = h;
            _pp.BackBufferWidth = (uint)w;
            _pp.BackBufferHeight = (uint)h;
            if (_reset(_dev, ref _pp) >= 0)
            {
                ApplyStates();
                Clear(0xFF0B0418);
                return true;
            }
            return false;
        }

        public bool EnsureReady()
        {
            if (_dev == IntPtr.Zero) return false;
            int hr = _testCoop(_dev);
            if (hr == 0) return true;
            if ((uint)hr == 0x88760869u)
            {
                if (_reset(_dev, ref _pp) >= 0)
                {
                    ApplyStates();
                    Clear(0xFF0B0418);
                    return true;
                }
            }
            return false;
        }

        public void Clear(uint argb)
        {
            if (_dev != IntPtr.Zero) _clear(_dev, 0, IntPtr.Zero, D3DCLEAR_TARGET, argb, 1.0f, 0);
        }

        public bool BeginScene() { return _dev != IntPtr.Zero && _beginScene(_dev) >= 0; }
        public void EndScene() { if (_dev != IntPtr.Zero) _endScene(_dev); }
        public void Present() { if (_dev != IntPtr.Zero) _present(_dev, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero); }

        public void SetAlphaBlend()
        {
            _setRs(_dev, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
            _setRs(_dev, D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
        }

        public void SetAdditiveBlend()
        {
            _setRs(_dev, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
            _setRs(_dev, D3DRS_DESTBLEND, D3DBLEND_ONE);
        }

        public void DrawTriangles(VwVertex[] verts, int triCount)
        {
            if (triCount <= 0) return;
            GCHandle h = GCHandle.Alloc(verts, GCHandleType.Pinned);
            try { _drawPrimUp(_dev, D3DPT_TRIANGLELIST, (uint)triCount, h.AddrOfPinnedObject(), _vertexStride); }
            finally { h.Free(); }
        }

        public void DrawLines(VwVertex[] verts, int lineCount)
        {
            if (lineCount <= 0) return;
            GCHandle h = GCHandle.Alloc(verts, GCHandleType.Pinned);
            try { _drawPrimUp(_dev, D3DPT_LINELIST, (uint)lineCount, h.AddrOfPinnedObject(), _vertexStride); }
            finally { h.Free(); }
        }

        public void Dispose()
        {
            if (_dev != IntPtr.Zero) { try { _devRelease(_dev); } catch { } _dev = IntPtr.Zero; }
            if (_d3d != IntPtr.Zero) { try { _d3dRelease(_d3d); } catch { } _d3d = IntPtr.Zero; }
        }
    }

    public sealed class VaporWinampForm : Form
    {
        private const int TotalCh = 10;
        private const int MaxTriVerts = 48000;
        private const int MaxLineVerts = 8192;
        private const int MaxStars = 72;
        private const int MaxSparks = 140;

        private readonly VwPipeReader _reader = new VwPipeReader();
        private VwD3D9 _d3d;
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly Random _rng = new Random(1992);

        private readonly VwVertex[] _veilVerts = new VwVertex[6];
        private readonly VwVertex[] _triVerts = new VwVertex[MaxTriVerts];
        private readonly VwVertex[] _lineVerts = new VwVertex[MaxLineVerts];
        private int _triCount;
        private int _lineCount;

        // Starfield for vaporwave sunset sky
        private readonly float[] _starX = new float[MaxStars];
        private readonly float[] _starY = new float[MaxStars];
        private readonly float[] _starPhase = new float[MaxStars];

        // Kaleidoscopic spark particles
        private struct Spark
        {
            public float X, Y, Vx, Vy, Life, MaxLife, Size;
            public int R, G, B;
        }
        private readonly Spark[] _sparks = new Spark[MaxSparks];
        private int _nextSpark;

        // Per-channel smoothed levels, falling Winamp peak-hold caps, trigger pulses
        private readonly float[] _chL = new float[TotalCh];
        private readonly float[] _chR = new float[TotalCh];
        private readonly float[] _chAvg = new float[TotalCh];
        private readonly float[] _chFreq = new float[TotalCh];
        private readonly float[] _chPulse = new float[TotalCh];
        private readonly float[] _barPeak = new float[TotalCh];
        private readonly float[] _barPeakVel = new float[TotalCh];
        private readonly float[] _specBands = new float[16];
        private readonly float[] _specPeak = new float[16];
        private readonly float[] _specVel = new float[16];

        private float _peakL, _peakR, _peakPsg;
        private float _beatFlash;
        private float _dacNorm;
        private float _gridScroll;
        private double _lastTime;
        private bool _inDemo = true;
        private bool _forceDemo;
        private bool _romLoaded;
        private bool _isPal;
        private bool _dacMode;
        private bool _muted;
        private int _preset;
        private bool _showHud = true;
        private bool _isFullscreen;
        private FormBorderStyle _savedBorder;
        private Rectangle _savedBounds;
        private bool _closed;

        private static readonly string[] PresetNames = new string[]
        {
            "VAPORWAVE SUN",
            "MILKDROP PLASMA",
            "WINAMP AVS"
        };

        private static readonly int[][] VaporPalette = new int[][]
        {
            new int[] { 1, 245, 255 },   // Aqua Cyan
            new int[] { 90, 255, 215 },  // Vapor Mint
            new int[] { 130, 170, 255 }, // Pastel Periwinkle
            new int[] { 190, 105, 255 }, // Synth Violet
            new int[] { 255, 62, 181 },  // Hot Pink
            new int[] { 255, 118, 120 }, // Sunset Coral (CH6 / DAC)
            new int[] { 255, 168, 88 },  // Miami Peach (PSG1)
            new int[] { 255, 224, 102 }, // Warm Sun Gold (PSG2)
            new int[] { 150, 255, 195 }, // Seafoam (PSG3)
            new int[] { 245, 232, 255 }  // Pearlescent White (Noise)
        };

        public VaporWinampForm()
        {
            Text = "PSMD MusicVis - VaporWinamp D3D9";
            ClientSize = new Size(1080, 620);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(11, 4, 24);
            KeyPreview = true;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.Opaque | ControlStyles.UserPaint, true);

            for (int i = 0; i < MaxStars; i++)
            {
                _starX[i] = (float)_rng.NextDouble();
                _starY[i] = (float)(_rng.NextDouble() * 0.50);
                _starPhase[i] = (float)(_rng.NextDouble() * Math.PI * 2.0);
            }

            KeyDown += OnKeyDownHandler;
            Resize += OnResizeHandler;
            FormClosing += OnFormClosingHandler;
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            _d3d = new VwD3D9(Handle, ClientSize.Width, ClientSize.Height);
            _reader.OnShutdown = RequestCloseFromPipe;
            _reader.Start();
            _lastTime = _clock.Elapsed.TotalSeconds;
            Application.Idle += OnApplicationIdle;
        }

        private void OnResizeHandler(object sender, EventArgs e)
        {
            if (_d3d != null && WindowState != FormWindowState.Minimized)
                _d3d.Resize(ClientSize.Width, ClientSize.Height);
        }

        private void OnKeyDownHandler(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape) { Close(); e.Handled = true; }
            else if (e.KeyCode == Keys.Space || e.KeyCode == Keys.M) { _preset = (_preset + 1) % PresetNames.Length; e.Handled = true; }
            else if (e.KeyCode == Keys.H) { _showHud = !_showHud; e.Handled = true; }
            else if (e.KeyCode == Keys.F || e.KeyCode == Keys.F11) { ToggleFullscreen(); e.Handled = true; }
            else if (e.KeyCode == Keys.D) { _forceDemo = !_forceDemo; e.Handled = true; }
        }

        private void ToggleFullscreen()
        {
            if (!_isFullscreen)
            {
                _savedBorder = FormBorderStyle;
                _savedBounds = Bounds;
                FormBorderStyle = FormBorderStyle.None;
                Bounds = Screen.FromControl(this).Bounds;
                _isFullscreen = true;
            }
            else
            {
                FormBorderStyle = _savedBorder;
                Bounds = _savedBounds;
                _isFullscreen = false;
            }
        }

        private void RequestCloseFromPipe()
        {
            if (_closed || IsDisposed || !IsHandleCreated) return;
            try
            {
                BeginInvoke(new MethodInvoker(delegate()
                {
                    if (!_closed && !IsDisposed) Close();
                }));
            }
            catch { }
        }

        private void OnFormClosingHandler(object sender, FormClosingEventArgs e)
        {
            if (_closed) return;
            _closed = true;
            Application.Idle -= OnApplicationIdle;
            _reader.Dispose();
            if (_d3d != null) { _d3d.Dispose(); _d3d = null; }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeMessage
        {
            public IntPtr hWnd;
            public uint Msg;
            public IntPtr WParam;
            public IntPtr LParam;
            public uint Time;
            public Point P;
        }

        [DllImport("user32.dll")]
        private static extern bool PeekMessage(out NativeMessage msg, IntPtr hWnd, uint min, uint max, uint remove);

        private void OnApplicationIdle(object sender, EventArgs e)
        {
            NativeMessage msg;
            while (!_closed && !PeekMessage(out msg, IntPtr.Zero, 0, 0, 0))
            {
                RenderFrame();
            }
        }

        private void RenderFrame()
        {
            if (_closed || _d3d == null || WindowState == FormWindowState.Minimized)
            {
                Thread.Sleep(15);
                return;
            }
            if (!_d3d.EnsureReady())
            {
                Thread.Sleep(20);
                return;
            }

            double now = _clock.Elapsed.TotalSeconds;
            float dt = (float)(now - _lastTime);
            if (dt < 0.001f) dt = 0.001f;
            if (dt > 0.05f) dt = 0.05f;
            _lastTime = now;

            SampleTelemetry(now, dt);
            if (_closed || IsDisposed) return;
            UpdatePeaksAndSparks(dt);

            float w = _d3d.Width;
            float h = _d3d.Height;
            if (!_d3d.BeginScene()) return;

            if (_preset == 0)
            {
                // Vaporwave Sunset: crisp sky + horizon + grid + LED spectrum
                _d3d.SetAlphaBlend();
                _triCount = 0;
                _lineCount = 0;
                DrawVaporwaveSky(w, h, (float)now);
                if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);

                _triCount = 0;
                _lineCount = 0;
                DrawVaporwaveSunAndMountains(w, h, (float)now);
                if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
                if (_lineCount > 0) _d3d.DrawLines(_lineVerts, _lineCount / 2);

                _triCount = 0;
                _lineCount = 0;
                _d3d.SetAdditiveBlend();
                DrawVaporwaveGridAndSpectrum(w, h, (float)now);
                DrawSparks();
                if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
                if (_lineCount > 0) _d3d.DrawLines(_lineVerts, _lineCount / 2);
            }
            else if (_preset == 1)
            {
                // MilkDrop / Geiss Plasma: soft persistent trails + additive kaleidoscope
                _d3d.SetAlphaBlend();
                SetQuad(_veilVerts, 0, 0, 0, w, h, Argb(28, 12, 4, 28));
                _d3d.DrawTriangles(_veilVerts, 2);

                _triCount = 0;
                _lineCount = 0;
                _d3d.SetAdditiveBlend();
                DrawMilkdropPlasma(w, h, (float)now);
                DrawSparks();
                if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
                if (_lineCount > 0) _d3d.DrawLines(_lineVerts, _lineCount / 2);
            }
            else
            {
                // Classic Winamp AVS: CRT backdrop + dual stereo superscope + LED tower
                _d3d.SetAlphaBlend();
                SetQuad(_veilVerts, 0, 0, 0, w, h, Argb(72, 6, 4, 18));
                _d3d.DrawTriangles(_veilVerts, 2);

                _triCount = 0;
                _lineCount = 0;
                _d3d.SetAdditiveBlend();
                DrawWinampAvs(w, h, (float)now);
                DrawSparks();
                if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
                if (_lineCount > 0) _d3d.DrawLines(_lineVerts, _lineCount / 2);
            }

            if (_showHud)
            {
                _triCount = 0;
                _d3d.SetAlphaBlend();
                DrawHud(w, h);
                if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
            }

            _d3d.EndScene();
            _d3d.Present();
        }

        private void SampleTelemetry(double now, float dt)
        {
            bool connected;
            bool shutdown = false;
            float decay = (float)Math.Exp(-dt * 9.0);
            float pulseDecay = (float)Math.Exp(-dt * 5.0);
            _beatFlash *= (float)Math.Exp(-dt * 7.5);

            float w = _d3d.Width;
            float h = _d3d.Height;

            lock (_reader.SyncRoot)
            {
                VwSnapshot st = _reader.State;
                if (st.ShutdownRequested) shutdown = true;
                connected = st.Connected;
                if (connected)
                {
                    _isPal = (st.GlobalFlags & 0x01) != 0;
                    _dacMode = (st.GlobalFlags & 0x02) != 0;
                    _muted = (st.GlobalFlags & 0x10) != 0;
                    _romLoaded = (st.GlobalFlags & 0x20) != 0;
                    _dacNorm = (st.YmDacSample - 128) / 128.0f;

                    float ml = st.YmPeakL / 255f;
                    float mr = st.YmPeakR / 255f;
                    float mp = st.PsgPeak / 255f;
                    _peakL = Smooth(_peakL, ml, decay);
                    _peakR = Smooth(_peakR, mr, decay);
                    _peakPsg = Smooth(_peakPsg, mp, decay);

                    for (int i = 0; i < 6; i++)
                    {
                        VwChannelState ch = st.Ym[i];
                        float vL = ch.VolL / 255f;
                        float vR = ch.VolR / 255f;
                        _chL[i] = Smooth(_chL[i], vL, decay);
                        _chR[i] = Smooth(_chR[i], vR, decay);
                        _chAvg[i] = (_chL[i] + _chR[i]) * 0.5f;
                        if (ch.FreqHz > 16f) _chFreq[i] = ch.FreqHz;
                        if (ch.Trigger != 0)
                        {
                            ch.Trigger = 0;
                            if (ch.Active != 0 && (ch.VolL > 2 || ch.VolR > 2))
                            {
                                _chPulse[i] = 1f;
                                if (i == 5 || i == 0) _beatFlash = Math.Max(_beatFlash, 0.9f);
                                SpawnKaleidoBurst(w * 0.5f, h * 0.5f, VaporPalette[i], (i == 5) ? 10 : 6);
                            }
                        }
                        else _chPulse[i] *= pulseDecay;
                    }

                    for (int j = 0; j < 4; j++)
                    {
                        int idx = 6 + j;
                        VwChannelState ch = st.Psg[j];
                        float v = ch.Volume / 255f;
                        _chL[idx] = Smooth(_chL[idx], v, decay);
                        _chR[idx] = _chL[idx];
                        _chAvg[idx] = _chL[idx];
                        if (ch.FreqHz > 16f) _chFreq[idx] = ch.FreqHz;
                        if (ch.Trigger != 0)
                        {
                            ch.Trigger = 0;
                            if (ch.Active != 0 && ch.Volume > 2)
                            {
                                _chPulse[idx] = 1f;
                                if (j == 3) _beatFlash = Math.Max(_beatFlash, 0.7f);
                                SpawnKaleidoBurst(w * 0.5f, h * 0.5f, VaporPalette[idx], (j == 3) ? 8 : 4);
                            }
                        }
                        else _chPulse[idx] *= pulseDecay;
                    }
                }
            }

            if (shutdown)
            {
                Close();
                return;
            }

            _inDemo = _forceDemo || !connected;
            if (_inDemo)
            {
                float beat = (float)(now * 1.9);
                float sub = beat - (float)Math.Floor(beat);
                int step = ((int)Math.Floor(beat * 2.0)) & 15;
                float kick = (float)Math.Pow(1.0 - sub, 2.5);
                _dacNorm = (float)Math.Sin(now * 28.0) * kick;
                float pL = 0f, pR = 0f, pP = 0f;

                for (int i = 0; i < 6; i++)
                {
                    float wv = 0.5f + 0.5f * (float)Math.Sin(now * (1.3 + i * 0.55) + i * 1.2);
                    float amp = (i == 5) ? (kick * 0.92f) : (0.18f + 0.68f * wv);
                    float tL = amp * ((i % 2 == 0) ? 1.0f : 0.45f);
                    float tR = amp * ((i % 2 == 1) ? 1.0f : 0.45f);
                    _chL[i] = Smooth(_chL[i], tL, decay);
                    _chR[i] = Smooth(_chR[i], tR, decay);
                    _chAvg[i] = (_chL[i] + _chR[i]) * 0.5f;
                    _chFreq[i] = 110f * (float)Math.Pow(2.0, (i * 4 + (step % 8)) / 12.0);
                    if (_chL[i] > pL) pL = _chL[i];
                    if (_chR[i] > pR) pR = _chR[i];
                    if (((step + i) % 4 == 0) && sub < dt * 2.2f)
                    {
                        _chPulse[i] = 1f;
                        if (i == 5) _beatFlash = 1f;
                        SpawnKaleidoBurst(w * 0.5f, h * 0.5f, VaporPalette[i], 6);
                    }
                    else _chPulse[i] *= pulseDecay;
                }
                for (int j = 0; j < 4; j++)
                {
                    int idx = 6 + j;
                    float amp = (j == 3)
                        ? (((step & 1) == 1) ? kick * 0.75f : 0.08f)
                        : (0.20f + 0.55f * (0.5f + 0.5f * (float)Math.Sin(now * (2.6 + j * 1.1))));
                    _chL[idx] = Smooth(_chL[idx], amp, decay);
                    _chR[idx] = _chL[idx];
                    _chAvg[idx] = _chL[idx];
                    _chFreq[idx] = 330f * (1f + j * 0.45f);
                    if (amp > pP) pP = amp;
                    if (j == 3 && sub < dt * 2.2f)
                    {
                        _chPulse[idx] = 1f;
                        SpawnKaleidoBurst(w * 0.5f, h * 0.5f, VaporPalette[idx], 6);
                    }
                    else _chPulse[idx] *= pulseDecay;
                }
                _peakL = Smooth(_peakL, pL, decay);
                _peakR = Smooth(_peakR, pR, decay);
                _peakPsg = Smooth(_peakPsg, pP, decay);
            }

            // Build 16 musical spectrum bands from the 10 channels for Winamp LED bars
            for (int b = 0; b < 16; b++)
            {
                float val = 0f;
                if (b < 6) val = _chL[b] * 0.85f + _chPulse[b] * 0.25f;
                else if (b < 12) val = _chR[11 - b] * 0.85f + _chPulse[11 - b] * 0.25f;
                else val = _chAvg[6 + (b - 12)] * 0.90f + _chPulse[6 + (b - 12)] * 0.25f;
                if (val > 1f) val = 1f;
                _specBands[b] = Smooth(_specBands[b], val, decay);
            }

            float speed = 0.28f + Math.Max(_peakL, _peakR) * 0.95f + _beatFlash * 0.45f;
            _gridScroll = (_gridScroll + dt * speed) % 1.0f;
        }

        private void UpdatePeaksAndSparks(float dt)
        {
            for (int i = 0; i < TotalCh; i++)
            {
                if (_chAvg[i] >= _barPeak[i])
                {
                    _barPeak[i] = _chAvg[i];
                    _barPeakVel[i] = 0f;
                }
                else
                {
                    _barPeakVel[i] += dt * 1.4f;
                    _barPeak[i] -= _barPeakVel[i] * dt;
                    if (_barPeak[i] < 0f) _barPeak[i] = 0f;
                }
            }
            for (int b = 0; b < 16; b++)
            {
                if (_specBands[b] >= _specPeak[b])
                {
                    _specPeak[b] = _specBands[b];
                    _specVel[b] = 0f;
                }
                else
                {
                    _specVel[b] += dt * 1.25f;
                    _specPeak[b] -= _specVel[b] * dt;
                    if (_specPeak[b] < 0f) _specPeak[b] = 0f;
                }
            }

            float drag = (float)Math.Exp(-dt * 2.4);
            for (int i = 0; i < MaxSparks; i++)
            {
                if (_sparks[i].Life <= 0f) continue;
                _sparks[i].Life -= dt;
                _sparks[i].X += _sparks[i].Vx * dt;
                _sparks[i].Y += _sparks[i].Vy * dt;
                _sparks[i].Vx *= drag;
                _sparks[i].Vy *= drag;
            }
        }

        private void SpawnKaleidoBurst(float cx, float cy, int[] rgb, int count)
        {
            for (int i = 0; i < count; i++)
            {
                int idx = _nextSpark;
                _nextSpark = (_nextSpark + 1) % MaxSparks;
                double ang = _rng.NextDouble() * Math.PI * 2.0;
                float spd = 70f + (float)(_rng.NextDouble() * 240.0);
                _sparks[idx].X = cx;
                _sparks[idx].Y = cy;
                _sparks[idx].Vx = (float)Math.Cos(ang) * spd;
                _sparks[idx].Vy = (float)Math.Sin(ang) * spd;
                _sparks[idx].MaxLife = 0.35f + (float)(_rng.NextDouble() * 0.45);
                _sparks[idx].Life = _sparks[idx].MaxLife;
                _sparks[idx].Size = 2.0f + (float)(_rng.NextDouble() * 3.8);
                _sparks[idx].R = rgb[0];
                _sparks[idx].G = rgb[1];
                _sparks[idx].B = rgb[2];
            }
        }

        private void DrawSparks()
        {
            for (int i = 0; i < MaxSparks; i++)
            {
                Spark s = _sparks[i];
                if (s.Life <= 0f) continue;
                float a = s.Life / s.MaxLife;
                float sz = s.Size * (0.6f + 0.8f * a);
                AddDiamond(s.X, s.Y, sz, Argb((int)(a * 220), s.R, s.G, s.B));
            }
        }

        private void DrawVaporwaveSky(float w, float h, float t)
        {
            float hy = h * 0.57f;
            // Sky gradient: deep purple -> vapor magenta -> glowing peach horizon
            AddQuadGradV(0, 0, w, hy * 0.58f, Argb(255, 11, 5, 34), Argb(255, 58, 12, 92));
            AddQuadGradV(0, hy * 0.58f, w, hy * 0.42f, Argb(255, 58, 12, 92), Argb(255, 224, 52, 146));
            // Lower glossy floor base
            AddQuadGradV(0, hy, w, h - hy, Argb(255, 28, 6, 48), Argb(255, 6, 3, 18));

            // Twinkling stars
            for (int i = 0; i < MaxStars; i++)
            {
                float sx = _starX[i] * w;
                float sy = _starY[i] * h;
                float tw = 0.45f + 0.55f * (float)Math.Sin(t * 2.2 + _starPhase[i]);
                float bright = tw * (0.55f + _peakPsg * 0.45f);
                float sz = 1.2f + (i % 3) * 0.7f + _chPulse[9] * 1.2f;
                AddQuad(sx, sy, sz, sz, Argb((int)(bright * 230), 230, 245, 255));
            }
        }

        private void DrawVaporwaveSunAndMountains(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float hy = h * 0.57f;
            float sunR = Math.Min(w, h) * (0.21f + _beatFlash * 0.025f + Math.Max(_peakL, _peakR) * 0.015f);
            float sunCy = hy - sunR * 0.16f;

            // Classic Outrun sliced gradient sun
            int strips = 42;
            for (int s = 0; s < strips; s++)
            {
                float f0 = s / (float)strips;
                float f1 = (s + 1) / (float)strips;
                float y0 = (sunCy - sunR) + f0 * sunR * 2f;
                float y1 = (sunCy - sunR) + f1 * sunR * 2f;
                if (y0 >= hy) break;
                if (y1 > hy) y1 = hy;

                // Animated cutout stripes on lower half of sun
                if (f0 > 0.42f)
                {
                    float stripePhase = (f0 * 8.5f - t * 0.35f) % 1.0f;
                    if (stripePhase < 0f) stripePhase += 1f;
                    float gapWidth = (f0 - 0.36f) * 0.85f;
                    if (stripePhase < gapWidth) continue;
                }

                float dy = (y0 + y1) * 0.5f - sunCy;
                if (Math.Abs(dy) >= sunR) continue;
                float halfW = (float)Math.Sqrt(sunR * sunR - dy * dy);
                int r = 255;
                int g = (int)(235 - f0 * 185);
                int b = (int)(90 + f0 * 115);
                AddQuad(cx - halfW, y0, halfW * 2f, (y1 - y0) + 0.8f, Argb(250, r, g, b));
            }

            // Neon wireframe mountain silhouettes on left and right of sun
            int segs = 28;
            float segW = w / segs;
            uint mFill = Argb(235, 16, 6, 36);
            uint mLine = Argb(200, 1, 245, 255);
            float prevX = 0f, prevY = hy;
            for (int i = 0; i <= segs; i++)
            {
                float x = i * segW;
                float distC = Math.Abs(x - cx) / (w * 0.5f);
                int ch = i % TotalCh;
                float ridge = (float)(Math.Sin(i * 0.85 + 0.6) * 0.5 + 0.5) * (0.55f + _chAvg[ch] * 0.65f);
                float mh = distC * distC * (h * 0.24f) * (0.35f + ridge);
                float y = hy - mh;
                if (i > 0)
                {
                    AddTri(prevX, prevY, x, y, x, hy, mFill);
                    AddTri(prevX, prevY, x, hy, prevX, hy, mFill);
                    AddLine(prevX, prevY, x, y, mLine);
                }
                prevX = x; prevY = y;
            }
        }

        private void DrawVaporwaveGridAndSpectrum(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float hy = h * 0.57f;

            // Bright horizon glow line
            AddQuad(0, hy - 2f, w, 4f, Argb(235, 255, 62, 181));
            AddQuad(0, hy - 8f, w, 16f, Argb(75, 255, 62, 181));

            // Perspective scrolling vaporwave grid
            int cols = 18;
            uint colVert = Argb(110, 255, 62, 181);
            for (int i = -cols / 2; i <= cols / 2; i++)
            {
                float topX = cx + i * (w * 0.028f);
                float botX = cx + i * (w * 0.145f);
                AddLine(topX, hy, botX, h, colVert);
            }
            int rows = 10;
            for (int r = 0; r < rows; r++)
            {
                float z = ((r / (float)rows) + (_gridScroll / rows)) % 1.0f;
                float y = hy + (h - hy) * (z * z);
                AddLine(0, y, w, y, Argb((int)(45 + z * 165), 1, 245, 255));
            }

            // Winamp-style 16-band LED spectrum sitting on horizon + glossy reflection
            float totalW = Math.Min(w * 0.80f, 840f);
            float startX = cx - totalW * 0.5f;
            float slotW = totalW / 16f;
            float barW = slotW * 0.72f;
            float maxH = h * 0.28f;
            int segs = 14;
            float segStep = maxH / segs;

            for (int b = 0; b < 16; b++)
            {
                float x = startX + b * slotW + (slotW - barW) * 0.5f;
                int lit = (int)(_specBands[b] * segs + 0.35f);
                if (lit > segs) lit = segs;
                for (int s = 0; s < lit; s++)
                {
                    float frac = s / (float)(segs - 1);
                    int r = (int)(1 + frac * 254);
                    int g = (int)(245 - frac * 175);
                    int bl = (int)(255 - frac * 65);
                    float y = hy - (s + 1) * segStep;
                    AddQuad(x, y + 1f, barW, segStep - 2f, Argb(215, r, g, bl));
                    // Subtle glossy reflection downward
                    if (s < 7)
                    {
                        float ry = hy + s * (segStep * 0.75f) + 3f;
                        AddQuad(x, ry, barW, segStep * 0.55f, Argb(48 - s * 5, r, g, bl));
                    }
                }
                // Classic Winamp falling peak-hold cap
                float py = hy - _specPeak[b] * maxH - 3f;
                if (_specPeak[b] > 0.02f)
                {
                    AddQuad(x, py, barW, 3f, Argb(245, 255, 255, 255));
                }
            }

            // Subtle CRT scanline sheen
            for (float sy = 0; sy < h; sy += 6f)
            {
                AddLine(0, sy, w, sy, Argb(18, 255, 255, 255));
            }
            // Keep unused time parameter meaningfully pulsing outer edge vignette corners
            float cornerA = 20f + 18f * (float)Math.Sin(t * 1.4) + _beatFlash * 40f;
            AddQuad(0, 0, 4f, h, Argb((int)cornerA, 1, 245, 255));
            AddQuad(w - 4f, 0, 4f, h, Argb((int)cornerA, 255, 62, 181));
        }

        private void DrawMilkdropPlasma(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float cy = h * 0.5f;
            float maxR = Math.Min(w, h) * 0.44f;

            // Rotating harmonic flower loops (one per YM2612 channel)
            for (int c = 0; c < 6; c++)
            {
                float amp = _chAvg[c];
                float baseR = maxR * (0.24f + c * 0.115f) + _chPulse[c] * 24f;
                float panX = (_chR[c] - _chL[c]) * 52f;
                int[] rgb = VaporPalette[c];
                int segs = 72;
                float petals = 3f + c + (float)Math.Min(4.0, Math.Log(Math.Max(32.0, _chFreq[c]) / 32.0) * 0.5);
                float rot = t * (0.35f + c * 0.12f) * ((c % 2 == 0) ? 1f : -1f);
                uint lineCol = Argb((int)(95 + amp * 155), rgb[0], rgb[1], rgb[2]);

                float px = 0f, py = 0f;
                for (int s = 0; s <= segs; s++)
                {
                    float a = (float)(s * Math.PI * 2.0 / segs);
                    float mod = (float)Math.Sin(a * petals + rot * 2.5f) * (12f + amp * 58f + _chPulse[c] * 20f);
                    float rr = baseR + mod;
                    float x = cx + panX + (float)Math.Cos(a + rot) * rr;
                    float y = cy + (float)Math.Sin(a + rot) * rr;
                    if (s > 0) AddLine(px, py, x, y, lineCol);
                    px = x; py = y;
                }
            }

            // 8-way kaleidoscopic PSG diamond ring
            for (int j = 0; j < 4; j++)
            {
                int idx = 6 + j;
                float amp = _chAvg[idx];
                int[] rgb = VaporPalette[idx];
                float orbit = maxR * (0.45f + amp * 0.42f + _chPulse[idx] * 0.15f);
                float baseAng = -t * (0.55f + j * 0.25f) + j * 0.78f;
                for (int sym = 0; sym < 4; sym++)
                {
                    float a = baseAng + sym * (float)(Math.PI * 0.5);
                    float px = cx + (float)Math.Cos(a) * orbit;
                    float py = cy + (float)Math.Sin(a) * orbit;
                    float sz = 7f + amp * 20f + _chPulse[idx] * 14f;
                    AddDiamond(px, py, sz * 1.4f, Argb(55, rgb[0], rgb[1], rgb[2]));
                    AddDiamond(px, py, sz, Argb(215, rgb[0], rgb[1], rgb[2]));
                }
            }

            // Central MilkDrop beat halo
            float haloR = 26f + _beatFlash * 55f + Math.Max(_peakL, _peakR) * 30f;
            AddDiamond(cx, cy, haloR, Argb((int)(45 + _beatFlash * 95), 255, 62, 181));
            AddDiamond(cx, cy, haloR * 0.55f, Argb((int)(65 + _beatFlash * 120), 1, 245, 255));
        }

        private void DrawWinampAvs(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float scopeTop = _showHud ? 68f : 26f;
            float scopeH = h * 0.34f;
            float scopeCy = scopeTop + scopeH * 0.5f;

            // Classic AVS CRT frame
            AddQuad(24f, scopeTop, w - 48f, scopeH, Argb(55, 18, 8, 42));
            AddLine(24f, scopeCy, w - 24f, scopeCy, Argb(50, 140, 110, 220));
            AddLine(24f, scopeTop, w - 24f, scopeTop, Argb(150, 1, 245, 255));
            AddLine(24f, scopeTop + scopeH, w - 24f, scopeTop + scopeH, Argb(150, 255, 62, 181));

            // Dual stereo Superscope waveforms (Cyan L / Hot Pink R)
            int pts = 110;
            float sw = (w - 64f) / (pts - 1);
            float prevLx = 0f, prevLy = scopeCy, prevRx = 0f, prevRy = scopeCy;
            for (int i = 0; i < pts; i++)
            {
                float u = i / (float)(pts - 1);
                float env = (float)Math.Sin(u * Math.PI);
                float x = 32f + i * sw;

                float yWaveL = 0f;
                float yWaveR = 0f;
                for (int c = 0; c < 6; c++)
                {
                    float freqScale = 2.0f + (float)Math.Min(18.0, _chFreq[c] / 55.0);
                    float phase = u * freqScale * (float)Math.PI + t * (5.5f + c * 1.4f);
                    yWaveL += (float)Math.Sin(phase) * _chL[c];
                    yWaveR += (float)Math.Sin(phase + 0.85f) * _chR[c];
                }
                yWaveL += _dacNorm * _chAvg[5] * 1.4f;
                yWaveR += _dacNorm * _chAvg[5] * 1.4f;
                yWaveL += (float)Math.Sin(u * 38.0f + t * 14.0f) * _peakPsg * 0.65f;
                yWaveR += (float)Math.Cos(u * 36.0f - t * 13.0f) * _peakPsg * 0.65f;

                float yL = scopeCy - 12f + yWaveL * env * (scopeH * 0.16f);
                float yR = scopeCy + 12f + yWaveR * env * (scopeH * 0.16f);
                if (i > 0)
                {
                    AddLine(prevLx, prevLy, x, yL, Argb(235, 1, 245, 255));
                    AddLine(prevRx, prevRy, x, yR, Argb(235, 255, 62, 181));
                }
                prevLx = x; prevLy = yL; prevRx = x; prevRy = yR;
            }

            // Classic Winamp 10-channel LED tower analyzer (YM1..6 + PSG1..3 + Noise)
            float towerTop = scopeTop + scopeH + 22f;
            float towerH = Math.Max(120f, h - towerTop - 36f);
            float baseLine = towerTop + towerH;
            float areaW = Math.Min(w - 64f, 940f);
            float startX = cx - areaW * 0.5f;
            float slotW = areaW / TotalCh;
            float barW = slotW * 0.68f;
            int segs = 18;
            float segStep = towerH / segs;

            for (int c = 0; c < TotalCh; c++)
            {
                float x = startX + c * slotW + (slotW - barW) * 0.5f;
                int lit = (int)(_chAvg[c] * segs + 0.4f);
                if (lit > segs) lit = segs;
                for (int s = 0; s < segs; s++)
                {
                    float frac = s / (float)(segs - 1);
                    float y = baseLine - (s + 1) * segStep;
                    if (s < lit)
                    {
                        int r = (int)(20 + frac * 235);
                        int g = (int)(255 - frac * 175);
                        int b = (int)(175 + frac * 35);
                        AddQuad(x, y + 1.5f, barW, segStep - 3f, Argb(225, r, g, b));
                    }
                    else
                    {
                        AddQuad(x, y + 1.5f, barW, segStep - 3f, Argb(24, 90, 60, 140));
                    }
                }
                if (_barPeak[c] > 0.02f)
                {
                    float py = baseLine - _barPeak[c] * towerH - 3f;
                    AddQuad(x, py, barW, 4f, Argb(250, 255, 255, 255));
                }
            }

            // Center beat flash bar
            float beatW = areaW * (0.15f + _beatFlash * 0.85f);
            AddQuad(cx - beatW * 0.5f, baseLine + 10f, beatW, 6f, Argb((int)(90 + _beatFlash * 165), 255, 62, 181));
        }

        private void DrawHud(float w, float h)
        {
            AddQuad(12f, 10f, 382f, 48f, Argb(190, 12, 5, 28));
            AddQuad(12f, 10f, 382f, 2f, _inDemo ? Argb(235, 255, 195, 70) : Argb(235, 1, 245, 255));

            string mode = _inDemo ? "DEMO" : (_romLoaded ? "PIPE OK" : "PIPE OK IDLE");
            string region = _isPal ? "PAL50" : "NTSC60";
            string extra = _muted ? " MUTE" : (_dacMode ? " DAC" : "");
            DrawText3x5(22f, 18f, 2.0f, mode + "  " + PresetNames[_preset], _inDemo ? Argb(255, 255, 200, 75) : Argb(255, 95, 255, 210));
            DrawText3x5(22f, 34f, 1.5f, region + extra + "  SPACE:PRESET  F:FULL  D:DEMO  H:HUD", Argb(215, 225, 205, 250));

            // Mini stereo YM L/R & PSG meter strip
            float my = 48f;
            AddQuad(22f, my, 108f, 5f, Argb(80, 60, 30, 95));
            AddQuad(22f, my, 108f * _peakL, 5f, Argb(245, 1, 245, 255));
            AddQuad(140f, my, 108f, 5f, Argb(80, 60, 30, 95));
            AddQuad(140f, my, 108f * _peakR, 5f, Argb(245, 255, 62, 181));
            AddQuad(258f, my, 124f, 5f, Argb(80, 60, 30, 95));
            AddQuad(258f, my, 124f * _peakPsg, 5f, Argb(245, 255, 224, 102));
        }

        private static float Smooth(float cur, float target, float decay)
        {
            return (target > cur) ? (cur + (target - cur) * 0.68f) : (target + (cur - target) * decay);
        }

        private static uint Argb(int a, int r, int g, int b)
        {
            if (a < 0) a = 0; else if (a > 255) a = 255;
            return ((uint)a << 24) | ((uint)(r & 255) << 16) | ((uint)(g & 255) << 8) | (uint)(b & 255);
        }

        private static void SetQuad(VwVertex[] v, int o, float x, float y, float w, float h, uint col)
        {
            v[o + 0].X = x;     v[o + 0].Y = y;     v[o + 0].Z = 0; v[o + 0].Rhw = 1; v[o + 0].Color = col;
            v[o + 1].X = x + w; v[o + 1].Y = y;     v[o + 1].Z = 0; v[o + 1].Rhw = 1; v[o + 1].Color = col;
            v[o + 2].X = x + w; v[o + 2].Y = y + h; v[o + 2].Z = 0; v[o + 2].Rhw = 1; v[o + 2].Color = col;
            v[o + 3].X = x;     v[o + 3].Y = y;     v[o + 3].Z = 0; v[o + 3].Rhw = 1; v[o + 3].Color = col;
            v[o + 4].X = x + w; v[o + 4].Y = y + h; v[o + 4].Z = 0; v[o + 4].Rhw = 1; v[o + 4].Color = col;
            v[o + 5].X = x;     v[o + 5].Y = y + h; v[o + 5].Z = 0; v[o + 5].Rhw = 1; v[o + 5].Color = col;
        }

        private void AddQuad(float x, float y, float w, float h, uint col)
        {
            if (_triCount + 6 > MaxTriVerts) return;
            SetQuad(_triVerts, _triCount, x, y, w, h, col);
            _triCount += 6;
        }

        private void AddQuadGradV(float x, float y, float w, float h, uint colTop, uint colBot)
        {
            if (_triCount + 6 > MaxTriVerts) return;
            int o = _triCount;
            _triVerts[o + 0].X = x;     _triVerts[o + 0].Y = y;     _triVerts[o + 0].Z = 0; _triVerts[o + 0].Rhw = 1; _triVerts[o + 0].Color = colTop;
            _triVerts[o + 1].X = x + w; _triVerts[o + 1].Y = y;     _triVerts[o + 1].Z = 0; _triVerts[o + 1].Rhw = 1; _triVerts[o + 1].Color = colTop;
            _triVerts[o + 2].X = x + w; _triVerts[o + 2].Y = y + h; _triVerts[o + 2].Z = 0; _triVerts[o + 2].Rhw = 1; _triVerts[o + 2].Color = colBot;
            _triVerts[o + 3].X = x;     _triVerts[o + 3].Y = y;     _triVerts[o + 3].Z = 0; _triVerts[o + 3].Rhw = 1; _triVerts[o + 3].Color = colTop;
            _triVerts[o + 4].X = x + w; _triVerts[o + 4].Y = y + h; _triVerts[o + 4].Z = 0; _triVerts[o + 4].Rhw = 1; _triVerts[o + 4].Color = colBot;
            _triVerts[o + 5].X = x;     _triVerts[o + 5].Y = y + h; _triVerts[o + 5].Z = 0; _triVerts[o + 5].Rhw = 1; _triVerts[o + 5].Color = colBot;
            _triCount += 6;
        }

        private void AddTri(float x0, float y0, float x1, float y1, float x2, float y2, uint col)
        {
            if (_triCount + 3 > MaxTriVerts) return;
            int o = _triCount;
            _triVerts[o + 0].X = x0; _triVerts[o + 0].Y = y0; _triVerts[o + 0].Z = 0; _triVerts[o + 0].Rhw = 1; _triVerts[o + 0].Color = col;
            _triVerts[o + 1].X = x1; _triVerts[o + 1].Y = y1; _triVerts[o + 1].Z = 0; _triVerts[o + 1].Rhw = 1; _triVerts[o + 1].Color = col;
            _triVerts[o + 2].X = x2; _triVerts[o + 2].Y = y2; _triVerts[o + 2].Z = 0; _triVerts[o + 2].Rhw = 1; _triVerts[o + 2].Color = col;
            _triCount += 3;
        }

        private void AddDiamond(float cx, float cy, float r, uint col)
        {
            if (_triCount + 6 > MaxTriVerts) return;
            int o = _triCount;
            _triVerts[o + 0].X = cx;     _triVerts[o + 0].Y = cy - r; _triVerts[o + 0].Z = 0; _triVerts[o + 0].Rhw = 1; _triVerts[o + 0].Color = col;
            _triVerts[o + 1].X = cx + r; _triVerts[o + 1].Y = cy;     _triVerts[o + 1].Z = 0; _triVerts[o + 1].Rhw = 1; _triVerts[o + 1].Color = col;
            _triVerts[o + 2].X = cx;     _triVerts[o + 2].Y = cy + r; _triVerts[o + 2].Z = 0; _triVerts[o + 2].Rhw = 1; _triVerts[o + 2].Color = col;
            _triVerts[o + 3].X = cx;     _triVerts[o + 3].Y = cy - r; _triVerts[o + 3].Z = 0; _triVerts[o + 3].Rhw = 1; _triVerts[o + 3].Color = col;
            _triVerts[o + 4].X = cx;     _triVerts[o + 4].Y = cy + r; _triVerts[o + 4].Z = 0; _triVerts[o + 4].Rhw = 1; _triVerts[o + 4].Color = col;
            _triVerts[o + 5].X = cx - r; _triVerts[o + 5].Y = cy;     _triVerts[o + 5].Z = 0; _triVerts[o + 5].Rhw = 1; _triVerts[o + 5].Color = col;
            _triCount += 6;
        }

        private void AddLine(float x0, float y0, float x1, float y1, uint col)
        {
            if (_lineCount + 2 > MaxLineVerts) return;
            _lineVerts[_lineCount].X = x0; _lineVerts[_lineCount].Y = y0; _lineVerts[_lineCount].Z = 0; _lineVerts[_lineCount].Rhw = 1; _lineVerts[_lineCount].Color = col;
            _lineVerts[_lineCount + 1].X = x1; _lineVerts[_lineCount + 1].Y = y1; _lineVerts[_lineCount + 1].Z = 0; _lineVerts[_lineCount + 1].Rhw = 1; _lineVerts[_lineCount + 1].Color = col;
            _lineCount += 2;
        }

        private void DrawText3x5(float x, float y, float scale, string text, uint col)
        {
            float cx = x;
            for (int i = 0; i < text.Length; i++)
            {
                ushort bits = GetGlyph3x5(text[i]);
                if (bits != 0)
                {
                    for (int row = 0; row < 5; row++)
                    {
                        for (int c = 0; c < 3; c++)
                        {
                            int bit = 14 - (row * 3 + c);
                            if (((bits >> bit) & 1) != 0)
                                AddQuad(cx + c * scale, y + row * scale, scale, scale, col);
                        }
                    }
                }
                cx += 4.2f * scale;
            }
        }

        private static ushort GetGlyph3x5(char ch)
        {
            switch (char.ToUpperInvariant(ch))
            {
                case 'A': return 0x2BED;
                case 'B': return 0x6BAE;
                case 'C': return 0x3923;
                case 'D': return 0x6B6E;
                case 'E': return 0x79A7;
                case 'F': return 0x79A4;
                case 'G': return 0x396B;
                case 'H': return 0x5BED;
                case 'I': return 0x7497;
                case 'K': return 0x5BAD;
                case 'L': return 0x4927;
                case 'M': return 0x5F6D;
                case 'N': return 0x5FFD;
                case 'O': return 0x7B6F;
                case 'P': return 0x7BE4;
                case 'R': return 0x7BAD;
                case 'S': return 0x79CF;
                case 'T': return 0x7492;
                case 'U': return 0x5B6F;
                case 'V': return 0x5B52;
                case 'W': return 0x5B7D;
                case '0': return 0x7B6F;
                case '1': return 0x2C97;
                case '2': return 0x73E7;
                case '3': return 0x73CF;
                case '4': return 0x5BC9;
                case '5': return 0x79CF;
                case '6': return 0x79EF;
                case '7': return 0x7292;
                case '8': return 0x7BEF;
                case '9': return 0x7BCF;
                case ':': return 0x0410;
                default:  return 0;
            }
        }
    }
}
'@

Add-Type -TypeDefinition $csharpSource -ReferencedAssemblies @('System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll') -ErrorAction Stop

$form = New-Object Psmd.Visualizers.VaporWinampForm
[void][System.Windows.Forms.Application]::Run($form)
$form.Dispose()
