<#
.SYNOPSIS
PSMD External Music Visualizer - PianoRoll_D3D9
Self-contained PowerShell + C# (Direct3D 9 COM vtable) real-time piano roll
connecting to the Psmd_MusicVis Named Pipe (256-byte Little-Endian protocol, magic "PSMD").

Controls:
  Space / M : Cycle preset (PIANO ROLL / STEREO SPLIT / LANE TRACKER)
  F / F11   : Toggle borderless fullscreen
  H         : Show / hide HUD (PIPE OK / DEMO, preset, YM L/R & PSG levels)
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
    public struct PrVertex
    {
        public float X;
        public float Y;
        public float Z;
        public float Rhw;
        public uint Color;
    }

    public sealed class PrChannelState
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

    public sealed class PrSnapshot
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
        public readonly PrChannelState[] Ym = new PrChannelState[6];
        public readonly PrChannelState[] Psg = new PrChannelState[4];

        public PrSnapshot()
        {
            for (int i = 0; i < 6; i++) Ym[i] = new PrChannelState();
            for (int i = 0; i < 4; i++) Psg[i] = new PrChannelState();
        }
    }

    public sealed class PrPipeReader : IDisposable
    {
        public const string PipeName = "Psmd_MusicVis";
        public const int PacketSize = 256;

        public readonly object SyncRoot = new object();
        public readonly PrSnapshot State = new PrSnapshot();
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
            _thread.Name = "PsmdPianoRollReader";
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

                            for (int i = 0; i < 6; i++)
                            {
                                int off = 0x20 + i * 16;
                                PrChannelState ch = State.Ym[i];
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
                                PrChannelState ch = State.Psg[j];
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

    internal sealed class PrD3D9 : IDisposable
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

        public PrD3D9(IntPtr hwnd, int width, int height)
        {
            _vertexStride = (uint)Marshal.SizeOf(typeof(PrVertex));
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
            Clear(0xFF060914);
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
                Clear(0xFF060914);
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
                    Clear(0xFF060914);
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

        public void DrawTriangles(PrVertex[] verts, int triCount)
        {
            if (triCount <= 0) return;
            GCHandle h = GCHandle.Alloc(verts, GCHandleType.Pinned);
            try { _drawPrimUp(_dev, D3DPT_TRIANGLELIST, (uint)triCount, h.AddrOfPinnedObject(), _vertexStride); }
            finally { h.Free(); }
        }

        public void DrawLines(PrVertex[] verts, int lineCount)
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

    public sealed class PianoRollForm : Form
    {
        private const int TotalCh = 10;       // 0..5 YM2612, 6..9 PSG
        private const int HistoryLen = 220;   // ~3.7s @ 60Hz
        private const int MinMidi = 24;       // C1
        private const int MaxMidi = 96;       // C7
        private const int NoteCount = MaxMidi - MinMidi + 1; // 73 keys
        private const int MaxTriVerts = 60000;
        private const int MaxLineVerts = 4096;

        private readonly PrPipeReader _reader = new PrPipeReader();
        private PrD3D9 _d3d;
        private readonly Stopwatch _clock = Stopwatch.StartNew();

        // Preallocated vertex buffers
        private readonly PrVertex[] _veilVerts = new PrVertex[6];
        private readonly PrVertex[] _triVerts = new PrVertex[MaxTriVerts];
        private readonly PrVertex[] _lineVerts = new PrVertex[MaxLineVerts];
        private int _triCount;
        private int _lineCount;

        // Ring buffer history [slice * TotalCh + ch]
        private readonly float[] _histMidi = new float[HistoryLen * TotalCh];
        private readonly byte[] _histVolL = new byte[HistoryLen * TotalCh];
        private readonly byte[] _histVolR = new byte[HistoryLen * TotalCh];
        private readonly byte[] _histFlags = new byte[HistoryLen * TotalCh]; // b0=active, b1=trigger, b2=isDrum, b3=whiteNoise
        private int _histHead;

        // Current live channel state
        private readonly float[] _curMidi = new float[TotalCh];
        private readonly float[] _curVolL = new float[TotalCh];
        private readonly float[] _curVolR = new float[TotalCh];
        private readonly float[] _curPulse = new float[TotalCh];
        private readonly byte[] _curFlags = new byte[TotalCh];
        private readonly byte[] _pendingTrig = new byte[TotalCh];

        // Trigger sparks on keyboard edge
        private struct Spark
        {
            public float X, Y, Vx, Vy, Life, MaxLife;
            public int R, G, B;
        }
        private const int MaxSparks = 96;
        private readonly Spark[] _sparks = new Spark[MaxSparks];
        private int _nextSpark;
        private readonly Random _rng = new Random();

        private float _peakL, _peakR, _peakPsg;
        private double _lastTime;
        private double _sampleAcc;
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
            "PIANO ROLL",
            "STEREO SPLIT",
            "LANE TRACKER"
        };

        private static readonly string[] ChLabels = new string[]
        {
            "FM1", "FM2", "FM3", "FM4", "FM5", "FM6", "PS1", "PS2", "PS3", "NOI"
        };

        private static readonly int[][] ChColors = new int[][]
        {
            new int[] { 0, 235, 255 },   // FM1 Cyan
            new int[] { 70, 145, 255 },  // FM2 Blue
            new int[] { 185, 90, 255 },  // FM3 Violet
            new int[] { 255, 65, 185 },  // FM4 Magenta
            new int[] { 255, 165, 45 },  // FM5 Amber
            new int[] { 255, 75, 95 },   // FM6 / DAC Coral
            new int[] { 75, 255, 155 },  // PSG1 Mint
            new int[] { 175, 255, 75 },  // PSG2 Lime
            new int[] { 255, 235, 85 },  // PSG3 Gold
            new int[] { 220, 235, 255 }  // Noise Ice White
        };

        private static readonly bool[] IsBlackKey = new bool[]
        {
            false, true, false, true, false, false, true, false, true, false, true, false
        };

        public PianoRollForm()
        {
            Text = "PSMD MusicVis - PianoRoll D3D9";
            ClientSize = new Size(1120, 640);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(6, 9, 20);
            KeyPreview = true;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.Opaque | ControlStyles.UserPaint, true);

            KeyDown += OnKeyDownHandler;
            Resize += OnResizeHandler;
            FormClosing += OnFormClosingHandler;
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            _d3d = new PrD3D9(Handle, ClientSize.Width, ClientSize.Height);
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
            UpdateSparks(dt);

            // Push history slice at fixed ~60 Hz cadence
            _sampleAcc += dt;
            double slicePeriod = _isPal ? (1.0 / 50.0) : (1.0 / 60.0);
            int maxPushes = 3;
            while (_sampleAcc >= slicePeriod && maxPushes-- > 0)
            {
                _sampleAcc -= slicePeriod;
                PushHistorySlice();
            }

            float w = _d3d.Width;
            float h = _d3d.Height;
            if (!_d3d.BeginScene()) return;

            // Soft dark trail veil (keeps faint glow while keeping notes crisp)
            _d3d.SetAlphaBlend();
            SetQuad(_veilVerts, 0, 0, 0, w, h, Argb(185, 6, 9, 20));
            _d3d.DrawTriangles(_veilVerts, 2);

            _triCount = 0;
            _lineCount = 0;

            if (_preset == 2)
                DrawLaneTracker(w, h);
            else
                DrawPianoRoll(w, h, _preset == 1);

            // Flush alpha base geometry
            if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);
            if (_lineCount > 0) _d3d.DrawLines(_lineVerts, _lineCount / 2);

            // Additive glow pass (sparks + live trigger halos)
            _triCount = 0;
            _lineCount = 0;
            _d3d.SetAdditiveBlend();
            DrawGlowPass(w, h);
            if (_triCount > 0) _d3d.DrawTriangles(_triVerts, _triCount / 3);

            // HUD overlay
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

        private void PushHistorySlice()
        {
            _histHead = (_histHead + 1) % HistoryLen;
            int baseIdx = _histHead * TotalCh;
            for (int c = 0; c < TotalCh; c++)
            {
                _histMidi[baseIdx + c] = _curMidi[c];
                _histVolL[baseIdx + c] = (byte)Math.Min(255, Math.Max(0, (int)(_curVolL[c] * 255f)));
                _histVolR[baseIdx + c] = (byte)Math.Min(255, Math.Max(0, (int)(_curVolR[c] * 255f)));
                byte fl = _curFlags[c];
                if (_pendingTrig[c] != 0)
                {
                    fl |= 2;
                    _pendingTrig[c] = 0;
                }
                _histFlags[baseIdx + c] = fl;
            }
        }

        private void SampleTelemetry(double now, float dt)
        {
            bool connected;
            bool shutdown = false;
            float decay = (float)Math.Exp(-dt * 11.0);
            float pulseDecay = (float)Math.Exp(-dt * 6.0);

            lock (_reader.SyncRoot)
            {
                PrSnapshot st = _reader.State;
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

                    float ml = st.YmPeakL / 255f;
                    float mr = st.YmPeakR / 255f;
                    float mp = st.PsgPeak / 255f;

                    _peakL = Smooth(_peakL, ml, decay);
                    _peakR = Smooth(_peakR, mr, decay);
                    _peakPsg = Smooth(_peakPsg, mp, decay);

                    for (int i = 0; i < 6; i++)
                    {
                        PrChannelState ch = st.Ym[i];
                        bool isDac = (ch.Flags & 1) != 0;
                        float vL = ch.VolL / 255f;
                        float vR = ch.VolR / 255f;
                        _curVolL[i] = vL;
                        _curVolR[i] = vR;
                        byte fl = 0;
                        if (ch.Active != 0 && (vL > 0.01f || vR > 0.01f)) fl |= 1;
                        if (isDac) fl |= 4;
                        _curFlags[i] = fl;
                        if (!isDac && ch.FreqHz > 16f && (fl & 1) != 0)
                            _curMidi[i] = FreqToMidi(ch.FreqHz);
                        else if ((fl & 1) == 0)
                            _curMidi[i] = 0f;

                        if (ch.Trigger != 0)
                        {
                            ch.Trigger = 0;
                            if ((fl & 1) != 0)
                            {
                                _pendingTrig[i] = 1;
                                _curPulse[i] = 1f;
                                SpawnKeySparks(i, _curMidi[i], isDac);
                            }
                        }
                        else
                        {
                            _curPulse[i] *= pulseDecay;
                        }
                    }

                    for (int j = 0; j < 4; j++)
                    {
                        int c = 6 + j;
                        PrChannelState ch = st.Psg[j];
                        bool isNoise = (j == 3);
                        bool isWhite = (ch.Flags & 2) != 0;
                        float v = ch.Volume / 255f;
                        _curVolL[c] = v;
                        _curVolR[c] = v;
                        byte fl = 0;
                        if (ch.Active != 0 && v > 0.01f) fl |= 1;
                        if (isNoise) fl |= 4;
                        if (isWhite) fl |= 8;
                        _curFlags[c] = fl;
                        if (!isNoise && ch.FreqHz > 16f && (fl & 1) != 0)
                            _curMidi[c] = FreqToMidi(ch.FreqHz);
                        else if ((fl & 1) == 0)
                            _curMidi[c] = 0f;

                        if (ch.Trigger != 0)
                        {
                            ch.Trigger = 0;
                            if ((fl & 1) != 0)
                            {
                                _pendingTrig[c] = 1;
                                _curPulse[c] = 1f;
                                SpawnKeySparks(c, _curMidi[c], isNoise);
                            }
                        }
                        else
                        {
                            _curPulse[c] *= pulseDecay;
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
                GenerateDemo(now, dt, decay, pulseDecay);
            }
        }

        private int _demoLastStep = -1;
        private static readonly int[] BassNotes = new int[] { 36, 36, 48, 36, 39, 39, 43, 41, 41, 48, 43, 43, 36, 43, 46, 43 };
        private static readonly int[] LeadNotes = new int[] { 72, 75, 79, 82, 79, 75, 77, 79, 72, 70, 67, 70, 72, 75, 79, 84 };
        private static readonly int[] PadChordA = new int[] { 48, 55, 60, 63 };
        private static readonly int[] PadChordB = new int[] { 53, 56, 60, 65 };

        private void GenerateDemo(double now, float dt, float decay, float pulseDecay)
        {
            double stepTime = now * 6.0; // 16th notes @ ~90 BPM
            int step = (int)Math.Floor(stepTime);
            bool newStep = (step != _demoLastStep);
            _demoLastStep = step;
            int s16 = step & 15;
            int bar = (step >> 4) & 3;
            float frac = (float)(stepTime - Math.Floor(stepTime));

            int[] chord = (bar < 2) ? PadChordA : PadChordB;
            float pL = 0f, pR = 0f, pP = 0f;

            // FM1: Bass
            SetDemoCh(0, BassNotes[s16], (float)Math.Pow(1.0 - frac, 0.7) * 0.85f, (float)Math.Pow(1.0 - frac, 0.7) * 0.80f, newStep, false, false, pulseDecay);
            // FM2: Lead
            SetDemoCh(1, LeadNotes[(s16 + bar * 2) & 15] + (bar == 3 ? 3 : 0), (float)Math.Pow(1.0 - frac, 0.5) * 0.70f, (float)Math.Pow(1.0 - frac, 0.5) * 0.90f, newStep && (s16 % 2 == 0 || s16 == 15), false, false, pulseDecay);
            // FM3: Left chord
            SetDemoCh(2, chord[1], 0.58f, 0.18f, newStep && s16 == 0, false, false, pulseDecay);
            // FM4: Right chord
            SetDemoCh(3, chord[2], 0.18f, 0.58f, newStep && s16 == 0, false, false, pulseDecay);
            // FM5: High counter-melody
            float vib = (float)Math.Sin(now * 16.0) * 0.18f;
            SetDemoCh(4, chord[3] + 12 + vib, 0.42f, 0.48f, newStep && (s16 == 0 || s16 == 6 || s16 == 10), false, false, pulseDecay);
            // FM6: DAC Kick/Snare pattern
            bool dacHit = (s16 == 0 || s16 == 4 || s16 == 8 || s16 == 12 || s16 == 14);
            float dacVol = dacHit ? (float)Math.Pow(1.0 - frac, 2.2) * 0.92f : 0.0f;
            SetDemoCh(5, 0f, dacVol, dacVol, newStep && dacHit, true, false, pulseDecay);

            // PSG 1-2: Fast arpeggio
            int arp = chord[s16 & 3] + 12;
            float psgV = (float)Math.Pow(1.0 - frac, 0.9) * 0.68f;
            SetDemoCh(6, arp, psgV, psgV, newStep, false, false, pulseDecay);
            SetDemoCh(7, arp + 12, psgV * 0.75f, psgV * 0.75f, newStep && (s16 & 1) == 0, false, false, pulseDecay);
            // PSG 3: Pedal tone
            SetDemoCh(8, chord[0] + 12, 0.36f, 0.36f, newStep && s16 == 0, false, false, pulseDecay);
            // PSG Noise: Hi-hat
            bool hat = (s16 & 1) == 1;
            float nVol = hat ? (float)Math.Pow(1.0 - frac, 2.8) * 0.62f : 0.0f;
            SetDemoCh(9, 0f, nVol, nVol, newStep && hat, true, (s16 % 4 == 3), pulseDecay);

            for (int i = 0; i < 6; i++) { if (_curVolL[i] > pL) pL = _curVolL[i]; if (_curVolR[i] > pR) pR = _curVolR[i]; }
            for (int j = 6; j < 10; j++) { if (_curVolL[j] > pP) pP = _curVolL[j]; }
            _peakL = Smooth(_peakL, pL, decay);
            _peakR = Smooth(_peakR, pR, decay);
            _peakPsg = Smooth(_peakPsg, pP, decay);
        }

        private void SetDemoCh(int c, float midi, float vL, float vR, bool trig, bool isDrum, bool whiteNoise, float pulseDecay)
        {
            _curMidi[c] = midi;
            _curVolL[c] = vL;
            _curVolR[c] = vR;
            byte fl = 0;
            if (vL > 0.02f || vR > 0.02f) fl |= 1;
            if (isDrum) fl |= 4;
            if (whiteNoise) fl |= 8;
            _curFlags[c] = fl;
            if (trig && (fl & 1) != 0)
            {
                _pendingTrig[c] = 1;
                _curPulse[c] = 1f;
                SpawnKeySparks(c, midi, isDrum);
            }
            else
            {
                _curPulse[c] *= pulseDecay;
            }
        }

        private void SpawnKeySparks(int ch, float midi, bool isDrum)
        {
            if (_d3d == null) return;
            float w = _d3d.Width;
            float h = _d3d.Height;
            float keyW = Math.Max(68f, w * 0.072f);
            float drumH = 54f;
            float topY = _showHud ? 58f : 12f;
            float rollH = Math.Max(120f, h - topY - drumH - 8f);
            float y;
            if (_preset == 2)
            {
                float laneH = (h - topY - 12f) / TotalCh;
                y = topY + ch * laneH + laneH * 0.5f;
            }
            else if (isDrum)
            {
                y = h - drumH * ((ch == 5) ? 0.68f : 0.28f);
            }
            else
            {
                float clamped = ClampMidi(midi);
                y = topY + (MaxMidi - clamped + 0.5f) * (rollH / NoteCount);
            }

            int[] rgb = ChColors[ch];
            int count = isDrum ? 7 : 4;
            for (int k = 0; k < count; k++)
            {
                int idx = _nextSpark;
                _nextSpark = (_nextSpark + 1) % MaxSparks;
                _sparks[idx].X = keyW + 2f;
                _sparks[idx].Y = y;
                _sparks[idx].Vx = 50f + (float)(_rng.NextDouble() * 190.0);
                _sparks[idx].Vy = (float)((_rng.NextDouble() - 0.5) * 90.0);
                _sparks[idx].MaxLife = 0.28f + (float)(_rng.NextDouble() * 0.30);
                _sparks[idx].Life = _sparks[idx].MaxLife;
                _sparks[idx].R = rgb[0];
                _sparks[idx].G = rgb[1];
                _sparks[idx].B = rgb[2];
            }
        }

        private void UpdateSparks(float dt)
        {
            float drag = (float)Math.Exp(-dt * 3.0);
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

        private void DrawPianoRoll(float w, float h, bool stereoSplitMode)
        {
            float keyW = Math.Max(68f, w * 0.072f);
            float drumH = 54f;
            float topY = _showHud ? 58f : 12f;
            float rollH = Math.Max(120f, h - topY - drumH - 8f);
            float keyH = rollH / NoteCount;
            float rollX = keyW + 2f;
            float rollW = Math.Max(64f, w - rollX - 10f);
            float sliceW = rollW / HistoryLen;

            // Background stripes for black keys + octave lines
            for (int m = MinMidi; m <= MaxMidi; m++)
            {
                int semi = m % 12;
                float y = topY + (MaxMidi - m) * keyH;
                if (IsBlackKey[semi])
                {
                    AddQuad(rollX, y, rollW, keyH, Argb(55, 2, 4, 10));
                }
                if (semi == 0)
                {
                    AddLine(rollX, y + keyH, rollX + rollW, y + keyH, Argb(70, 80, 120, 190));
                }
            }

            // Vertical time beat lines scrolling rightward
            for (int i = 0; i < HistoryLen; i += 15)
            {
                int age = (i + _histHead) % 15;
                float x = rollX + (i + (15 - age)) * sliceW;
                if (x >= rollX && x <= rollX + rollW)
                    AddLine(x, topY, x, topY + rollH, Argb(32, 95, 135, 210));
            }

            // Drum strip background (bottom)
            float drumY = h - drumH - 4f;
            AddQuad(0, drumY, w, drumH, Argb(180, 10, 13, 28));
            AddLine(0, drumY, w, drumY, Argb(110, 90, 130, 210));
            AddLine(0, drumY + drumH * 0.5f, w, drumY + drumH * 0.5f, Argb(45, 90, 130, 210));
            DrawText3x5(8f, drumY + 8f, 1.8f, "DAC", Argb(220, 255, 120, 135));
            DrawText3x5(8f, drumY + drumH * 0.5f + 8f, 1.8f, "NOI", Argb(220, 215, 235, 255));

            // Scrolling note history (age 0 = newest near keyboard on left -> older to the right)
            for (int age = HistoryLen - 1; age >= 0; age--)
            {
                int sIdx = (_histHead - age + HistoryLen) % HistoryLen;
                int baseIdx = sIdx * TotalCh;
                float x = rollX + age * sliceW;
                float fade = 1.0f - (age / (float)HistoryLen) * 0.55f;
                float bw = Math.Max(sliceW + 0.6f, 2.0f);

                for (int c = 0; c < TotalCh; c++)
                {
                    byte fl = _histFlags[baseIdx + c];
                    if ((fl & 1) == 0) continue;

                    float vL = _histVolL[baseIdx + c] / 255f;
                    float vR = _histVolR[baseIdx + c] / 255f;
                    float vMax = (vL >= vR) ? vL : vR;
                    if (vMax < 0.02f) continue;

                    bool isTrig = (fl & 2) != 0;
                    bool isDrum = (fl & 4) != 0;
                    int[] rgb = ChColors[c];
                    int alpha = (int)((110 + vMax * 145) * fade);

                    if (isDrum)
                    {
                        float rowY = (c == 5) ? drumY : (drumY + drumH * 0.5f);
                        float rowH = drumH * 0.5f - 2f;
                        float bh = Math.Max(3f, rowH * vMax);
                        uint col = isTrig ? Argb(255, 255, 255, 255) : Argb(alpha, rgb[0], rgb[1], rgb[2]);
                        AddQuad(x, rowY + (rowH - bh) * 0.5f + 1f, bw, bh, col);
                    }
                    else
                    {
                        float midi = _histMidi[baseIdx + c];
                        if (midi < MinMidi - 0.5f || midi > MaxMidi + 0.5f) continue;
                        float y = topY + (MaxMidi - midi) * keyH;
                        float noteH = Math.Max(keyH * (0.65f + 0.35f * vMax), 3.0f);
                        float ny = y + (keyH - noteH) * 0.5f;

                        if (stereoSplitMode)
                        {
                            // Upper half = Left level/cyan tint, Lower half = Right level/magenta tint
                            float hHalf = noteH * 0.5f;
                            AddQuad(x, ny, bw, hHalf, Argb((int)((90 + vL * 165) * fade), rgb[0] / 2, Math.Min(255, rgb[1] + 55), 255));
                            AddQuad(x, ny + hHalf, bw, hHalf, Argb((int)((90 + vR * 165) * fade), 255, rgb[1] / 2, Math.Min(255, rgb[2] + 55)));
                        }
                        else
                        {
                            AddQuad(x, ny, bw, noteH, Argb(alpha, rgb[0], rgb[1], rgb[2]));
                        }

                        if (isTrig)
                        {
                            AddQuad(x, ny - 1f, Math.Max(bw, 3.0f), noteH + 2f, Argb((int)(235 * fade), 255, 255, 255));
                        }
                    }
                }
            }

            // Piano keyboard on the left (white keys first, black keys on top)
            for (int m = MinMidi; m <= MaxMidi; m++)
            {
                int semi = m % 12;
                if (IsBlackKey[semi]) continue;
                float y = topY + (MaxMidi - m) * keyH;
                AddQuad(0, y + 0.5f, keyW - 1f, Math.Max(1.0f, keyH - 1f), Argb(240, 224, 232, 244));
                if (semi == 0)
                {
                    DrawText3x5(4f, y + Math.Max(0f, (keyH - 5f) * 0.5f), 1.0f, "C" + ((m / 12) - 1), Argb(220, 40, 55, 85));
                }
            }
            for (int m = MinMidi; m <= MaxMidi; m++)
            {
                int semi = m % 12;
                if (!IsBlackKey[semi]) continue;
                float y = topY + (MaxMidi - m) * keyH;
                AddQuad(0, y + 0.4f, keyW * 0.62f, Math.Max(1.0f, keyH - 0.8f), Argb(255, 18, 22, 34));
            }

            // Highlight active keys on keyboard
            for (int c = 0; c < TotalCh; c++)
            {
                byte fl = _curFlags[c];
                if ((fl & 1) == 0 || (fl & 4) != 0) continue;
                int note = (int)Math.Round(ClampMidi(_curMidi[c]));
                float y = topY + (MaxMidi - note) * keyH;
                float kw = IsBlackKey[note % 12] ? (keyW * 0.62f) : (keyW - 1f);
                int[] rgb = ChColors[c];
                float amp = Math.Max(_curVolL[c], _curVolR[c]);
                AddQuad(0, y, kw, Math.Max(2.0f, keyH), Argb((int)(145 + amp * 110), rgb[0], rgb[1], rgb[2]));
                if (_curPulse[c] > 0.2f)
                {
                    AddQuad(kw - 5f, y, 5f, Math.Max(2.0f, keyH), Argb((int)(_curPulse[c] * 255), 255, 255, 255));
                }
            }

            // Separator bar between keyboard and roll
            AddQuad(keyW - 1f, topY, 3f, rollH, Argb(210, 70, 120, 220));
        }

        private void DrawLaneTracker(float w, float h)
        {
            float keyW = Math.Max(68f, w * 0.072f);
            float topY = _showHud ? 58f : 12f;
            float usableH = Math.Max(200f, h - topY - 12f);
            float laneH = usableH / TotalCh;
            float rollX = keyW + 4f;
            float rollW = Math.Max(64f, w - rollX - 10f);
            float sliceW = rollW / HistoryLen;

            for (int c = 0; c < TotalCh; c++)
            {
                float ly = topY + c * laneH;
                int[] rgb = ChColors[c];
                bool active = (_curFlags[c] & 1) != 0;
                AddQuad(0, ly + 1f, w, laneH - 2f, (c % 2 == 0) ? Argb(140, 10, 14, 28) : Argb(140, 14, 18, 36));
                AddQuad(0, ly + 1f, keyW, laneH - 2f, active ? Argb(210, rgb[0] / 3, rgb[1] / 3, rgb[2] / 3) : Argb(210, 14, 18, 30));
                AddQuad(keyW - 3f, ly + 1f, 3f, laneH - 2f, active ? Argb(240, rgb[0], rgb[1], rgb[2]) : Argb(90, rgb[0], rgb[1], rgb[2]));
                DrawText3x5(10f, ly + laneH * 0.5f - 5f, 2.0f, ChLabels[c], active ? Argb(255, 255, 255, 255) : Argb(190, rgb[0], rgb[1], rgb[2]));

                float baseMid = ly + laneH * 0.5f;
                for (int age = HistoryLen - 1; age >= 0; age--)
                {
                    int sIdx = (_histHead - age + HistoryLen) % HistoryLen;
                    int idx = sIdx * TotalCh + c;
                    byte fl = _histFlags[idx];
                    if ((fl & 1) == 0) continue;

                    float vL = _histVolL[idx] / 255f;
                    float vR = _histVolR[idx] / 255f;
                    float amp = Math.Max(vL, vR);
                    if (amp < 0.02f) continue;

                    float x = rollX + age * sliceW;
                    float fade = 1.0f - (age / (float)HistoryLen) * 0.5f;
                    float bw = Math.Max(sliceW + 0.5f, 2.0f);
                    float yOff = 0f;
                    if ((fl & 4) == 0)
                    {
                        float norm = (ClampMidi(_histMidi[idx]) - MinMidi) / (float)(MaxMidi - MinMidi);
                        yOff = (0.5f - norm) * (laneH * 0.56f);
                    }
                    float barH = Math.Max(3f, (laneH * 0.36f) * amp);
                    uint col = ((fl & 2) != 0) ? Argb((int)(255 * fade), 255, 255, 255) : Argb((int)((115 + amp * 140) * fade), rgb[0], rgb[1], rgb[2]);
                    AddQuad(x, baseMid + yOff - barH * 0.5f, bw, barH, col);
                }
            }
        }

        private void DrawGlowPass(float w, float h)
        {
            float keyW = Math.Max(68f, w * 0.072f);
            float drumH = 54f;
            float topY = _showHud ? 58f : 12f;
            float rollH = Math.Max(120f, h - topY - drumH - 8f);
            float keyH = rollH / NoteCount;

            // Live trigger edge bloom on keyboard
            for (int c = 0; c < TotalCh; c++)
            {
                if (_curPulse[c] <= 0.05f) continue;
                int[] rgb = ChColors[c];
                float p = _curPulse[c];
                float y;
                if (_preset == 2)
                {
                    float laneH = (h - topY - 12f) / TotalCh;
                    y = topY + c * laneH + laneH * 0.5f;
                }
                else if ((_curFlags[c] & 4) != 0)
                {
                    y = h - drumH * ((c == 5) ? 0.68f : 0.28f);
                }
                else
                {
                    float note = ClampMidi(_curMidi[c]);
                    y = topY + (MaxMidi - note + 0.5f) * keyH;
                }
                float r = 10f + p * 22f;
                AddQuad(keyW - r * 0.6f, y - r, r * 1.4f, r * 2f, Argb((int)(p * 110), rgb[0], rgb[1], rgb[2]));
            }

            // Sparks
            for (int i = 0; i < MaxSparks; i++)
            {
                Spark s = _sparks[i];
                if (s.Life <= 0f) continue;
                float a = s.Life / s.MaxLife;
                float sz = 2.0f + a * 3.0f;
                AddQuad(s.X - sz, s.Y - sz, sz * 2f, sz * 2f, Argb((int)(a * 210), s.R, s.G, s.B));
            }
        }

        private void DrawHud(float w, float h)
        {
            AddQuad(10f, 8f, w - 20f, 42f, Argb(200, 8, 12, 26));
            AddQuad(10f, 8f, w - 20f, 2f, _inDemo ? Argb(230, 255, 190, 50) : Argb(230, 50, 255, 165));

            string mode = _inDemo ? "DEMO" : (_romLoaded ? "PIPE OK" : "PIPE OK IDLE");
            string region = _isPal ? "PAL50" : "NTSC60";
            string extra = _muted ? " MUTE" : (_dacMode ? " DAC" : "");
            DrawText3x5(20f, 18f, 2.0f, mode + "  " + PresetNames[_preset], _inDemo ? Argb(255, 255, 200, 75) : Argb(255, 85, 255, 180));
            DrawText3x5(20f, 34f, 1.5f, region + extra + "  SPACE:PRESET  F:FULL  H:HUD  ESC:EXIT", Argb(205, 195, 215, 245));

            // Right-aligned stereo YM L/R & PSG gauges
            float mx = Math.Max(420f, w - 340f);
            DrawText3x5(mx - 22f, 18f, 1.6f, "L", Argb(230, 0, 235, 255));
            AddQuad(mx, 18f, 92f, 8f, Argb(80, 40, 60, 95));
            AddQuad(mx, 18f, 92f * _peakL, 8f, Argb(240, 0, 235, 255));

            DrawText3x5(mx + 102f, 18f, 1.6f, "R", Argb(230, 255, 65, 200));
            AddQuad(mx + 120f, 18f, 92f, 8f, Argb(80, 40, 60, 95));
            AddQuad(mx + 120f, 18f, 92f * _peakR, 8f, Argb(240, 255, 65, 200));

            DrawText3x5(mx + 220f, 18f, 1.6f, "P", Argb(230, 120, 255, 140));
            AddQuad(mx + 236f, 18f, 84f, 8f, Argb(80, 40, 60, 95));
            AddQuad(mx + 236f, 18f, 84f * _peakPsg, 8f, Argb(240, 120, 255, 140));
        }

        private static float Smooth(float cur, float target, float decay)
        {
            return (target > cur) ? (cur + (target - cur) * 0.7f) : (target + (cur - target) * decay);
        }

        private static float FreqToMidi(float hz)
        {
            if (hz < 16f) return MinMidi;
            return (float)(69.0 + 12.0 * Math.Log(hz / 440.0, 2.0));
        }

        private static float ClampMidi(float midi)
        {
            if (midi < MinMidi) return MinMidi;
            if (midi > MaxMidi) return MaxMidi;
            return midi;
        }

        private static uint Argb(int a, int r, int g, int b)
        {
            if (a < 0) a = 0; else if (a > 255) a = 255;
            return ((uint)a << 24) | ((uint)(r & 255) << 16) | ((uint)(g & 255) << 8) | (uint)(b & 255);
        }

        private static void SetQuad(PrVertex[] v, int o, float x, float y, float w, float h, uint col)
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
                case 'W': return 0x5B7D;
                case 'X': return 0x5AAD;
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

$form = New-Object Psmd.Visualizers.PianoRollForm
[void][System.Windows.Forms.Application]::Run($form)
$form.Dispose()
