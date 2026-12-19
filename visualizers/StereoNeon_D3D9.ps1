<#
.SYNOPSIS
PSMD External Music Visualizer - StereoNeon_D3D9
Self-contained PowerShell + C# (Direct3D 9 COM vtable) visualizer connecting
to the Psmd_MusicVis Named Pipe (256-byte Little-Endian protocol, magic "PSMD").

Controls:
  Space / M : Cycle visual preset (STEREO NEON / WARP TUNNEL / SCOPE RINGS)
  F / F11   : Toggle borderless fullscreen
  H         : Show / hide HUD (PIPE OK / DEMO, preset, YM L/R & PSG levels)
  Esc       : Close cleanly and dispose D3D9 + pipe reader
#>

$ErrorActionPreference = 'Stop'

# Ensure STA thread for WinForms
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    $psExe = (Get-Process -Id $PID).Path
    if ([string]::IsNullOrEmpty($psExe)) { $psExe = 'powershell.exe' }
    & $psExe -STA -NoProfile -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path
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
    public struct VertexRhwColor
    {
        public float X;
        public float Y;
        public float Z;
        public float Rhw;
        public uint Color;
    }

    public sealed class VisChannelState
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
        public byte Extra; // VolumeReg for PSG
        public byte NoiseMode;
    }

    public sealed class VisSnapshot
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
        public long LastPacketTick;
        public readonly VisChannelState[] Ym = new VisChannelState[6];
        public readonly VisChannelState[] Psg = new VisChannelState[4];

        public VisSnapshot()
        {
            for (int i = 0; i < 6; i++) Ym[i] = new VisChannelState();
            for (int i = 0; i < 4; i++) Psg[i] = new VisChannelState();
        }
    }

    public sealed class MusicPipeReader : IDisposable
    {
        public const string PipeName = "Psmd_MusicVis";
        public const int PacketSize = 256;

        public readonly object SyncRoot = new object();
        public readonly VisSnapshot State = new VisSnapshot();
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
            _thread.Name = "PsmdMusicVisReader";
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
                            if (n <= 0)
                            {
                                throw new EndOfStreamException("Pipe closed");
                            }
                            offset += n;
                        }

                        if (!_running) break;

                        // Validate Magic "PSMD" & Version 1
                        if (_buf[0] != (byte)'P' || _buf[1] != (byte)'S' || _buf[2] != (byte)'M' || _buf[3] != (byte)'D')
                        {
                            continue;
                        }
                        uint ver = ReadUInt32LE(_buf, 0x04);
                        if (ver != 1u)
                        {
                            continue;
                        }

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
                            State.GlobalFlags = _buf[0x0C];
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
                            State.LastPacketTick = Stopwatch.GetTimestamp();

                            for (int i = 0; i < 6; i++)
                            {
                                int off = 0x20 + i * 16;
                                VisChannelState ch = State.Ym[i];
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
                                VisChannelState ch = State.Psg[j];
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
                    // Timeout or disconnected -> retry after ~250ms
                }
                finally
                {
                    lock (SyncRoot)
                    {
                        State.Connected = false;
                    }
                    _pipe = null;
                    if (client != null)
                    {
                        try { client.Dispose(); } catch { }
                    }
                }

                if (_running)
                {
                    Thread.Sleep(250);
                }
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

    internal sealed class D3D9Context : IDisposable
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

        private const uint D3DFVF_XYZRHW = 0x004;
        private const uint D3DFVF_DIFFUSE = 0x040;
        private const uint FVF_RHW_COLOR = D3DFVF_XYZRHW | D3DFVF_DIFFUSE;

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
        private delegate int CreateDeviceDel(
            IntPtr self, uint adapter, uint devType, IntPtr hFocus,
            uint behaviorFlags, ref D3DPRESENT_PARAMETERS pp, out IntPtr device);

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
        private readonly IntPtr _hwnd;
        private readonly uint _vertexStride;

        public bool UsingSoftwareVp { get; private set; }
        public int Width { get; private set; }
        public int Height { get; private set; }

        public D3D9Context(IntPtr hwnd, int width, int height)
        {
            _hwnd = hwnd;
            _vertexStride = (uint)Marshal.SizeOf(typeof(VertexRhwColor));
            Width = Math.Max(64, width);
            Height = Math.Max(64, height);

            _d3d = Direct3DCreate9(D3D_SDK_VERSION);
            if (_d3d == IntPtr.Zero)
            {
                throw new InvalidOperationException("Direct3DCreate9 failed (d3d9.dll).");
            }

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
            {
                UsingSoftwareVp = true;
                hr = createDev(_d3d, 0, D3DDEVTYPE_HAL, hwnd, D3DCREATE_SOFTWARE_VERTEXPROCESSING, ref _pp, out _dev);
            }
            if (hr < 0 || _dev == IntPtr.Zero)
            {
                Dispose();
                throw new InvalidOperationException(string.Format("IDirect3D9::CreateDevice failed (HRESULT 0x{0:X8}).", hr));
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

            ApplyDefaultStates();
            Clear(0xFF04060E);
        }

        private static T GetVtbl<T>(IntPtr comPtr, int index) where T : class
        {
            IntPtr vtbl = Marshal.ReadIntPtr(comPtr);
            IntPtr fn = Marshal.ReadIntPtr(vtbl, index * IntPtr.Size);
            return Marshal.GetDelegateForFunctionPointer(fn, typeof(T)) as T;
        }

        private void ApplyDefaultStates()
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
            int hr = _reset(_dev, ref _pp);
            if (hr >= 0)
            {
                ApplyDefaultStates();
                Clear(0xFF04060E);
                return true;
            }
            return false;
        }

        public bool EnsureReady()
        {
            if (_dev == IntPtr.Zero) return false;
            int hr = _testCoop(_dev);
            if (hr == 0) return true;
            // D3DERR_DEVICENOTRESET = 0x88760869
            if ((uint)hr == 0x88760869u)
            {
                if (_reset(_dev, ref _pp) >= 0)
                {
                    ApplyDefaultStates();
                    Clear(0xFF04060E);
                    return true;
                }
            }
            return false;
        }

        public void Clear(uint argb)
        {
            if (_dev != IntPtr.Zero) _clear(_dev, 0, IntPtr.Zero, D3DCLEAR_TARGET, argb, 1.0f, 0);
        }

        public bool BeginScene()
        {
            return _dev != IntPtr.Zero && _beginScene(_dev) >= 0;
        }

        public void EndScene()
        {
            if (_dev != IntPtr.Zero) _endScene(_dev);
        }

        public void Present()
        {
            if (_dev != IntPtr.Zero) _present(_dev, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        }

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

        public void DrawTriangles(VertexRhwColor[] verts, int triCount)
        {
            if (triCount <= 0) return;
            GCHandle h = GCHandle.Alloc(verts, GCHandleType.Pinned);
            try
            {
                _drawPrimUp(_dev, D3DPT_TRIANGLELIST, (uint)triCount, h.AddrOfPinnedObject(), _vertexStride);
            }
            finally
            {
                h.Free();
            }
        }

        public void DrawLines(VertexRhwColor[] verts, int lineCount)
        {
            if (lineCount <= 0) return;
            GCHandle h = GCHandle.Alloc(verts, GCHandleType.Pinned);
            try
            {
                _drawPrimUp(_dev, D3DPT_LINELIST, (uint)lineCount, h.AddrOfPinnedObject(), _vertexStride);
            }
            finally
            {
                h.Free();
            }
        }

        public void Dispose()
        {
            if (_dev != IntPtr.Zero)
            {
                try { _devRelease(_dev); } catch { }
                _dev = IntPtr.Zero;
            }
            if (_d3d != IntPtr.Zero)
            {
                try { _d3dRelease(_d3d); } catch { }
                _d3d = IntPtr.Zero;
            }
        }
    }

    public sealed class StereoNeonForm : Form
    {
        private const int MaxTriVerts = 24000;
        private const int MaxLineVerts = 4096;
        private const int MaxParticles = 120;

        private readonly MusicPipeReader _reader = new MusicPipeReader();
        private D3D9Context _d3d;
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly Random _rng = new Random();

        // Preallocated vertex buffers (zero per-frame heap allocations)
        private readonly VertexRhwColor[] _veilVerts = new VertexRhwColor[6];
        private readonly VertexRhwColor[] _triVerts = new VertexRhwColor[MaxTriVerts];
        private readonly VertexRhwColor[] _lineVerts = new VertexRhwColor[MaxLineVerts];
        private int _triCount;
        private int _lineCount;

        // Smoothed telemetry state (6 YM + 4 PSG)
        private readonly float[] _ymSmoothL = new float[6];
        private readonly float[] _ymSmoothR = new float[6];
        private readonly float[] _ymPulse = new float[6];
        private readonly float[] _ymFreq = new float[6];
        private readonly float[] _psgSmooth = new float[4];
        private readonly float[] _psgPulse = new float[4];
        private readonly float[] _psgFreq = new float[4];
        private float _peakLSmooth;
        private float _peakRSmooth;
        private float _psgPeakSmooth;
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

        private struct Particle
        {
            public float X, Y, Vx, Vy, Life, MaxLife, Size;
            public int R, G, B;
        }
        private readonly Particle[] _particles = new Particle[MaxParticles];
        private int _nextParticle;

        private static readonly string[] PresetNames = new string[]
        {
            "STEREO NEON",
            "WARP TUNNEL",
            "SCOPE RINGS"
        };

        private static readonly int[][] YmColors = new int[][]
        {
            new int[] { 0, 235, 255 },   // CH1 Cyan
            new int[] { 80, 140, 255 },  // CH2 Electric Blue
            new int[] { 190, 90, 255 },  // CH3 Violet
            new int[] { 255, 60, 190 },  // CH4 Magenta
            new int[] { 255, 165, 40 },  // CH5 Amber
            new int[] { 255, 70, 90 }    // CH6 Coral / DAC
        };

        private static readonly int[][] PsgColors = new int[][]
        {
            new int[] { 90, 255, 160 },  // T1 Mint
            new int[] { 180, 255, 80 },  // T2 Lime
            new int[] { 255, 235, 90 },  // T3 Yellow
            new int[] { 220, 235, 255 }  // Noise Ice White
        };

        public StereoNeonForm()
        {
            Text = "PSMD MusicVis - StereoNeon D3D9";
            ClientSize = new Size(1024, 576);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(4, 6, 14);
            KeyPreview = true;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.Opaque | ControlStyles.UserPaint, true);

            KeyDown += OnKeyDownHandler;
            Resize += OnResizeHandler;
            FormClosing += OnFormClosingHandler;
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            _d3d = new D3D9Context(Handle, ClientSize.Width, ClientSize.Height);
            _reader.OnShutdown = RequestCloseFromPipe;
            _reader.Start();
            _lastTime = _clock.Elapsed.TotalSeconds;
            Application.Idle += OnApplicationIdle;
        }

        private void OnResizeHandler(object sender, EventArgs e)
        {
            if (_d3d != null && WindowState != FormWindowState.Minimized)
            {
                _d3d.Resize(ClientSize.Width, ClientSize.Height);
            }
        }

        private void OnKeyDownHandler(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape)
            {
                Close();
                e.Handled = true;
            }
            else if (e.KeyCode == Keys.Space || e.KeyCode == Keys.M)
            {
                _preset = (_preset + 1) % PresetNames.Length;
                e.Handled = true;
            }
            else if (e.KeyCode == Keys.H)
            {
                _showHud = !_showHud;
                e.Handled = true;
            }
            else if (e.KeyCode == Keys.F || e.KeyCode == Keys.F11)
            {
                ToggleFullscreen();
                e.Handled = true;
            }
            else if (e.KeyCode == Keys.D)
            {
                _forceDemo = !_forceDemo;
                e.Handled = true;
            }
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
            if (_d3d != null)
            {
                _d3d.Dispose();
                _d3d = null;
            }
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
            UpdateParticles(dt);

            float w = _d3d.Width;
            float h = _d3d.Height;

            if (!_d3d.BeginScene()) return;

            // 1. Semi-transparent trail veil (alpha blend)
            _d3d.SetAlphaBlend();
            uint veilAlpha = (_preset == 1) ? 0x26u : 0x36u;
            uint veilColor = (veilAlpha << 24) | 0x040610u;
            SetQuad(_veilVerts, 0, 0, 0, w, h, veilColor);
            _d3d.DrawTriangles(_veilVerts, 2);

            // 2. Additive neon geometry
            _triCount = 0;
            _lineCount = 0;
            _d3d.SetAdditiveBlend();

            if (_preset == 0) DrawPresetStereoNeon(w, h, (float)now);
            else if (_preset == 1) DrawPresetWarpTunnel(w, h, (float)now);
            else DrawPresetScopeRings(w, h, (float)now);

            DrawParticles();

            if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
            if (_lineCount > 0) _d3d.DrawLines(_lineVerts, _lineCount / 2);

            // 3. Optional crisp vector HUD (alpha backdrop + bitmap-block text)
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
            float decay = (float)Math.Exp(-dt * 9.5);
            float pulseDecay = (float)Math.Exp(-dt * 5.2);

            float w = _d3d.Width;
            float h = _d3d.Height;

            lock (_reader.SyncRoot)
            {
                VisSnapshot st = _reader.State;
                if (st.ShutdownRequested)
                {
                    shutdown = true;
                }
                connected = st.Connected;
                if (connected)
                {
                    _isPal = (st.GlobalFlags & 0x01) != 0;
                    _dacMode = (st.GlobalFlags & 0x02) != 0;
                    _muted = (st.GlobalFlags & 0x10) != 0;
                    _romLoaded = (st.GlobalFlags & 0x20) != 0;

                    float maxL = st.YmPeakL / 255.0f;
                    float maxR = st.YmPeakR / 255.0f;
                    float maxP = st.PsgPeak / 255.0f;

                    _peakLSmooth = Smooth(_peakLSmooth, maxL, decay);
                    _peakRSmooth = Smooth(_peakRSmooth, maxR, decay);
                    _psgPeakSmooth = Smooth(_psgPeakSmooth, maxP, decay);

                    for (int i = 0; i < 6; i++)
                    {
                        VisChannelState ch = st.Ym[i];
                        float vL = ch.VolL / 255.0f;
                        float vR = ch.VolR / 255.0f;
                        _ymSmoothL[i] = Smooth(_ymSmoothL[i], vL, decay);
                        _ymSmoothR[i] = Smooth(_ymSmoothR[i], vR, decay);
                        if (ch.FreqHz > 1f) _ymFreq[i] = ch.FreqHz;
                        if (ch.Trigger != 0)
                        {
                            ch.Trigger = 0;
                            if (ch.Active != 0 && (ch.VolL > 2 || ch.VolR > 2))
                            {
                                _ymPulse[i] = 1.0f;
                                SpawnBurst(w * 0.5f + ((vR - vL) * w * 0.25f), h * 0.52f, YmColors[i], 8 + (int)((vL + vR) * 6));
                            }
                        }
                        else
                        {
                            _ymPulse[i] *= pulseDecay;
                        }
                    }

                    for (int j = 0; j < 4; j++)
                    {
                        VisChannelState ch = st.Psg[j];
                        float v = ch.Volume / 255.0f;
                        _psgSmooth[j] = Smooth(_psgSmooth[j], v, decay);
                        if (ch.FreqHz > 1f) _psgFreq[j] = ch.FreqHz;
                        if (ch.Trigger != 0)
                        {
                            ch.Trigger = 0;
                            if (ch.Active != 0 && ch.Volume > 2)
                            {
                                _psgPulse[j] = 1.0f;
                                float px = w * (0.20f + j * 0.20f);
                                SpawnBurst(px, h * 0.22f, PsgColors[j], (j == 3) ? 10 : 5);
                            }
                        }
                        else
                        {
                            _psgPulse[j] *= pulseDecay;
                        }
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
                float beat = (float)(now * 2.15);
                float sub = beat - (float)Math.Floor(beat);
                int step = ((int)Math.Floor(beat * 2.0)) & 15;

                float pL = 0f, pR = 0f, pP = 0f;
                for (int i = 0; i < 6; i++)
                {
                    float phase = (float)(now * (1.2 + i * 0.53) + i * 1.1);
                    float wave = 0.5f + 0.5f * (float)Math.Sin(phase);
                    float panL = (i % 2 == 0) ? 0.95f : 0.45f;
                    float panR = (i % 2 == 1) ? 0.95f : 0.45f;
                    float amp = (0.18f + 0.65f * wave) * (i == 5 ? (float)Math.Pow(1.0f - sub, 2.2) : 1.0f);
                    float tL = amp * panL;
                    float tR = amp * panR;
                    _ymSmoothL[i] = Smooth(_ymSmoothL[i], tL, decay);
                    _ymSmoothR[i] = Smooth(_ymSmoothR[i], tR, decay);
                    _ymFreq[i] = 110f * (float)Math.Pow(2.0, (i * 5 + (step % 7)) / 12.0);
                    if (tL > pL) pL = tL;
                    if (tR > pR) pR = tR;

                    bool trig = ((step + i * 3) % 8 == 0) && sub < dt * 2.4f;
                    if (trig)
                    {
                        _ymPulse[i] = 1.0f;
                        SpawnBurst(w * 0.5f + (panR - panL) * w * 0.25f, h * 0.52f, YmColors[i], 6);
                    }
                    else
                    {
                        _ymPulse[i] *= pulseDecay;
                    }
                }
                for (int j = 0; j < 4; j++)
                {
                    float v = (j == 3)
                        ? (((step & 1) == 1) ? (float)Math.Pow(1.0f - sub, 3.0) * 0.85f : 0.08f)
                        : (0.20f + 0.55f * (0.5f + 0.5f * (float)Math.Sin(now * (2.4 + j * 1.3))));
                    _psgSmooth[j] = Smooth(_psgSmooth[j], v, decay);
                    _psgFreq[j] = 440f * (1f + j * 0.5f);
                    if (v > pP) pP = v;
                    if (j == 3 && sub < dt * 2.4f)
                    {
                        _psgPulse[j] = 1.0f;
                        SpawnBurst(w * 0.80f, h * 0.22f, PsgColors[3], 6);
                    }
                    else
                    {
                        _psgPulse[j] *= pulseDecay;
                    }
                }
                _peakLSmooth = Smooth(_peakLSmooth, pL, decay);
                _peakRSmooth = Smooth(_peakRSmooth, pR, decay);
                _psgPeakSmooth = Smooth(_psgPeakSmooth, pP, decay);
            }
        }

        private static float Smooth(float cur, float target, float decay)
        {
            return (target > cur) ? (cur + (target - cur) * 0.65f) : (target + (cur - target) * decay);
        }

        private void SpawnBurst(float x, float y, int[] rgb, int count)
        {
            for (int i = 0; i < count; i++)
            {
                int idx = _nextParticle;
                _nextParticle = (_nextParticle + 1) % MaxParticles;
                double ang = _rng.NextDouble() * Math.PI * 2.0;
                float spd = 55f + (float)(_rng.NextDouble() * 210.0);
                _particles[idx].X = x;
                _particles[idx].Y = y;
                _particles[idx].Vx = (float)Math.Cos(ang) * spd;
                _particles[idx].Vy = (float)Math.Sin(ang) * spd;
                _particles[idx].MaxLife = 0.35f + (float)(_rng.NextDouble() * 0.45);
                _particles[idx].Life = _particles[idx].MaxLife;
                _particles[idx].Size = 2.5f + (float)(_rng.NextDouble() * 4.5);
                _particles[idx].R = rgb[0];
                _particles[idx].G = rgb[1];
                _particles[idx].B = rgb[2];
            }
        }

        private void UpdateParticles(float dt)
        {
            float drag = (float)Math.Exp(-dt * 2.2);
            for (int i = 0; i < MaxParticles; i++)
            {
                if (_particles[i].Life <= 0f) continue;
                _particles[i].Life -= dt;
                _particles[i].X += _particles[i].Vx * dt;
                _particles[i].Y += _particles[i].Vy * dt;
                _particles[i].Vx *= drag;
                _particles[i].Vy *= drag;
            }
        }

        private void DrawParticles()
        {
            for (int i = 0; i < MaxParticles; i++)
            {
                Particle p = _particles[i];
                if (p.Life <= 0f) continue;
                float a = p.Life / p.MaxLife;
                float sz = p.Size * (0.6f + 0.8f * a);
                uint col = Argb((int)(a * 220), p.R, p.G, p.B);
                AddQuad(p.X - sz, p.Y - sz, sz * 2f, sz * 2f, col);
            }
        }

        private void DrawPresetStereoNeon(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float baseY = h * 0.82f;
            float maxBarH = h * 0.48f;

            // Perspective neon floor grid
            int gridCols = 14;
            float horizonY = h * 0.56f;
            uint gridCol = Argb(55, 40, 120, 255);
            for (int i = -gridCols / 2; i <= gridCols / 2; i++)
            {
                float topX = cx + i * (w * 0.032f);
                float botX = cx + i * (w * 0.125f);
                AddLine(topX, horizonY, botX, h, gridCol);
            }
            for (int r = 0; r < 6; r++)
            {
                float z = ((r / 6.0f) + (t * 0.45f) % (1.0f / 6.0f));
                float y = horizonY + (h - horizonY) * (z * z);
                uint hc = Argb((int)(25 + z * 65), 160, 50, 255);
                AddLine(0, y, w, y, hc);
            }

            // Central stereo divider + L/R pulsing ribbons
            float meterW = w * 0.40f;
            float lW = meterW * _peakLSmooth;
            float rW = meterW * _peakRSmooth;
            AddQuad(cx - lW, h * 0.87f, lW, 8f, Argb(200, 0, 230, 255));
            AddQuad(cx - lW - 4f, h * 0.86f, lW + 4f, 16f, Argb(65, 0, 210, 255));
            AddQuad(cx, h * 0.87f, rW, 8f, Argb(200, 255, 65, 200));
            AddQuad(cx, h * 0.86f, rW + 4f, 16f, Argb(65, 255, 65, 200));

            // Dual-sided YM2612 stereo pillars (CH1..CH6)
            float gap = Math.Min(w * 0.064f, 72f);
            float barW = gap * 0.56f;
            for (int i = 0; i < 6; i++)
            {
                int[] rgb = YmColors[i];
                float hL = 10f + _ymSmoothL[i] * maxBarH + _ymPulse[i] * 26f;
                float hR = 10f + _ymSmoothR[i] * maxBarH + _ymPulse[i] * 26f;
                float xL = cx - 22f - (i + 1) * gap;
                float xR = cx + 22f + i * gap;

                // Left pillar (glow + core)
                AddQuad(xL - 6f, baseY - hL - 6f, barW + 12f, hL + 12f, Argb((int)(55 + _ymPulse[i] * 110), rgb[0], rgb[1], rgb[2]));
                AddQuad(xL, baseY - hL, barW, hL, Argb(215, rgb[0], rgb[1], rgb[2]));
                AddQuad(xL + 2f, baseY - hL, barW - 4f, 6f, Argb(240, 255, 255, 255));

                // Right pillar (glow + core)
                AddQuad(xR - 6f, baseY - hR - 6f, barW + 12f, hR + 12f, Argb((int)(55 + _ymPulse[i] * 110), rgb[0], rgb[1], rgb[2]));
                AddQuad(xR, baseY - hR, barW, hR, Argb(215, rgb[0], rgb[1], rgb[2]));
                AddQuad(xR + 2f, baseY - hR, barW - 4f, 6f, Argb(240, 255, 255, 255));

                // Reflection below floor
                AddQuad(xL, baseY + 6f, barW, hL * 0.22f, Argb(55, rgb[0], rgb[1], rgb[2]));
                AddQuad(xR, baseY + 6f, barW, hR * 0.22f, Argb(55, rgb[0], rgb[1], rgb[2]));
            }

            // Floating PSG Tone 1-3 + Noise neon diamonds along top arc
            for (int j = 0; j < 4; j++)
            {
                float px = w * (0.20f + j * 0.20f);
                float py = h * 0.21f + (float)Math.Sin(t * 2.2 + j * 1.4) * 10f;
                float r = 14f + _psgSmooth[j] * 42f + _psgPulse[j] * 20f;
                int[] rgb = PsgColors[j];
                AddDiamond(px, py, r * 1.35f, Argb((int)(50 + _psgPulse[j] * 90), rgb[0], rgb[1], rgb[2]));
                AddDiamond(px, py, r, Argb(210, rgb[0], rgb[1], rgb[2]));
                AddDiamond(px, py, r * 0.42f, Argb(235, 255, 255, 255));
            }
        }

        private void DrawPresetWarpTunnel(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float cy = h * 0.5f;
            float energy = Math.Max(_peakLSmooth, _peakRSmooth);
            float baseR = Math.Min(w, h) * 0.46f;

            // Concentric warp rings
            int rings = 10;
            for (int k = 0; k < rings; k++)
            {
                float z = ((k / (float)rings) + (t * (0.35f + energy * 0.65f))) % 1.0f;
                float rad = baseR * (0.12f + z * z * 1.35f);
                int[] rgb = YmColors[k % 6];
                uint col = Argb((int)(z * (130 + energy * 100)), rgb[0], rgb[1], rgb[2]);
                DrawRingLines(cx, cy, rad, 12, t * 0.35f + k * 0.15f, col);
            }

            // 10 radial laser spokes (6 YM + 4 PSG)
            for (int i = 0; i < 6; i++)
            {
                float ang = (float)(t * 0.45 + i * (Math.PI * 2.0 / 6.0));
                float amp = (_ymSmoothL[i] + _ymSmoothR[i]) * 0.5f;
                float len = baseR * (0.28f + amp * 0.85f + _ymPulse[i] * 0.25f);
                float dx = (float)Math.Cos(ang) * len;
                float dy = (float)Math.Sin(ang) * len;
                int[] rgb = YmColors[i];
                AddLine(cx, cy, cx + dx, cy + dy, Argb(220, rgb[0], rgb[1], rgb[2]));
                AddDiamond(cx + dx, cy + dy, 6f + _ymPulse[i] * 14f, Argb(220, rgb[0], rgb[1], rgb[2]));
            }
            for (int j = 0; j < 4; j++)
            {
                float ang = (float)(-t * 0.8 + j * (Math.PI * 0.5));
                float len = baseR * (0.22f + _psgSmooth[j] * 0.65f);
                float dx = (float)Math.Cos(ang) * len;
                float dy = (float)Math.Sin(ang) * len;
                int[] rgb = PsgColors[j];
                AddDiamond(cx + dx, cy + dy, 7f + _psgPulse[j] * 12f, Argb(215, rgb[0], rgb[1], rgb[2]));
            }

            // Outer stereo L/R side bars
            float sL = h * 0.72f * _peakLSmooth;
            float sR = h * 0.72f * _peakRSmooth;
            AddQuad(18f, cy - sL * 0.5f, 12f, sL, Argb(200, 0, 235, 255));
            AddQuad(w - 30f, cy - sR * 0.5f, 12f, sR, Argb(200, 255, 60, 190));
        }

        private void DrawPresetScopeRings(float w, float h, float t)
        {
            float cx = w * 0.5f;
            float cy = h * 0.5f;
            float maxR = Math.Min(w, h) * 0.43f;

            // 6 YM harmonic rings reacting to L/R stereo balance & frequency
            for (int i = 0; i < 6; i++)
            {
                float amp = (_ymSmoothL[i] + _ymSmoothR[i]) * 0.5f;
                float panOffset = (_ymSmoothR[i] - _ymSmoothL[i]) * 48f;
                float r = maxR * (0.24f + i * 0.125f) + _ymPulse[i] * 16f + amp * 14f;
                int segs = 36;
                int[] rgb = YmColors[i];
                uint col = Argb((int)(110 + amp * 140), rgb[0], rgb[1], rgb[2]);
                float freqMul = 2.0f + (float)Math.Min(10.0, Math.Log(Math.Max(32.0, _ymFreq[i]) / 32.0) * 1.6);

                float prevX = 0f, prevY = 0f;
                for (int s = 0; s <= segs; s++)
                {
                    float a = (float)(s * Math.PI * 2.0 / segs);
                    float wob = (float)Math.Sin(a * freqMul + t * (2.5 + i * 0.7)) * (amp * 24f + _ymPulse[i] * 12f);
                    float rr = r + wob;
                    float x = cx + panOffset + (float)Math.Cos(a) * rr;
                    float y = cy + (float)Math.Sin(a) * rr;
                    if (s > 0) AddLine(prevX, prevY, x, y, col);
                    prevX = x; prevY = y;
                }
            }

            // 4 PSG orbiting beacons
            for (int j = 0; j < 4; j++)
            {
                float a = t * (0.9f + j * 0.35f) + j * 1.57f;
                float orb = maxR * 0.92f;
                float px = cx + (float)Math.Cos(a) * orb;
                float py = cy + (float)Math.Sin(a) * orb;
                float sz = 10f + _psgSmooth[j] * 26f + _psgPulse[j] * 16f;
                int[] rgb = PsgColors[j];
                AddDiamond(px, py, sz * 1.4f, Argb(60, rgb[0], rgb[1], rgb[2]));
                AddDiamond(px, py, sz, Argb(225, rgb[0], rgb[1], rgb[2]));
            }
        }

        private void DrawRingLines(float cx, float cy, float r, int segs, float rot, uint col)
        {
            float px = 0f, py = 0f;
            for (int i = 0; i <= segs; i++)
            {
                float a = rot + (float)(i * Math.PI * 2.0 / segs);
                float x = cx + (float)Math.Cos(a) * r;
                float y = cy + (float)Math.Sin(a) * r;
                if (i > 0) AddLine(px, py, x, y, col);
                px = x; py = y;
            }
        }

        private void DrawHud(float w, float h)
        {
            // Dark translucent HUD card top-left
            AddQuad(12f, 12f, 344f, 66f, Argb(170, 6, 10, 22));
            AddQuad(12f, 12f, 344f, 2f, _inDemo ? Argb(220, 255, 190, 50) : Argb(220, 40, 255, 160));

            string mode = _inDemo ? "DEMO" : (_romLoaded ? "PIPE OK" : "PIPE OK IDLE");
            string region = _isPal ? "PAL50" : "NTSC60";
            string extra = _muted ? " MUTE" : (_dacMode ? " DAC" : "");
            DrawText5x7(22f, 22f, 2.0f, mode + "  " + PresetNames[_preset], _inDemo ? Argb(255, 255, 200, 70) : Argb(255, 90, 255, 180));
            DrawText5x7(22f, 40f, 1.8f, region + extra + "  SPACE:PRESET  F:FULL  H:HUD", Argb(215, 205, 220, 245));

            // Mini YM L/R & PSG meter bars
            float by = 62f;
            AddQuad(22f, by, 96f, 6f, Argb(90, 40, 60, 90));
            AddQuad(22f, by, 96f * _peakLSmooth, 6f, Argb(240, 0, 235, 255));
            AddQuad(128f, by, 96f, 6f, Argb(90, 40, 60, 90));
            AddQuad(128f, by, 96f * _peakRSmooth, 6f, Argb(240, 255, 65, 200));
            AddQuad(234f, by, 96f, 6f, Argb(90, 40, 60, 90));
            AddQuad(234f, by, 96f * _psgPeakSmooth, 6f, Argb(240, 120, 255, 140));
        }

        private static uint Argb(int a, int r, int g, int b)
        {
            if (a < 0) a = 0; else if (a > 255) a = 255;
            return ((uint)a << 24) | ((uint)(r & 255) << 16) | ((uint)(g & 255) << 8) | (uint)(b & 255);
        }

        private static void SetQuad(VertexRhwColor[] v, int off, float x, float y, float w, float h, uint col)
        {
            v[off + 0].X = x;     v[off + 0].Y = y;     v[off + 0].Z = 0; v[off + 0].Rhw = 1; v[off + 0].Color = col;
            v[off + 1].X = x + w; v[off + 1].Y = y;     v[off + 1].Z = 0; v[off + 1].Rhw = 1; v[off + 1].Color = col;
            v[off + 2].X = x + w; v[off + 2].Y = y + h; v[off + 2].Z = 0; v[off + 2].Rhw = 1; v[off + 2].Color = col;
            v[off + 3].X = x;     v[off + 3].Y = y;     v[off + 3].Z = 0; v[off + 3].Rhw = 1; v[off + 3].Color = col;
            v[off + 4].X = x + w; v[off + 4].Y = y + h; v[off + 4].Z = 0; v[off + 4].Rhw = 1; v[off + 4].Color = col;
            v[off + 5].X = x;     v[off + 5].Y = y + h; v[off + 5].Z = 0; v[off + 5].Rhw = 1; v[off + 5].Color = col;
        }

        private void AddQuad(float x, float y, float w, float h, uint col)
        {
            if (_triCount + 6 > MaxTriVerts) return;
            SetQuad(_triVerts, _triCount, x, y, w, h, col);
            _triCount += 6;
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

        // Minimal 3x5 bitmap-block font rendered with zero allocations in D3D9
        private void DrawText5x7(float x, float y, float scale, string text, uint col)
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
                            {
                                AddQuad(cx + c * scale, y + row * scale, scale, scale, col);
                            }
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

$form = New-Object Psmd.Visualizers.StereoNeonForm
[void][System.Windows.Forms.Application]::Run($form)
$form.Dispose()
