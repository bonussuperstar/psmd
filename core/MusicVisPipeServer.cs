using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Threading;

namespace Psmd.Core
{
    /// <summary>
    /// Non-blocking, multiclient Named Pipe server broadcasting fixed 256-byte
    /// Little-Endian audio telemetry packets ("PSMD", version 1) to external
    /// music visualizers (e.g. visualizers\StereoNeon_D3D9.ps1).
    /// </summary>
    public sealed class MusicVisPipeServer : IDisposable
    {
        public const string DefaultPipeName = "Psmd_MusicVis";
        public const int PacketSize = 256;
        public const uint ProtocolVersion = 1u;
        public const int MaxClients = 8;

        [StructLayout(LayoutKind.Explicit)]
        private struct FloatBits
        {
            [FieldOffset(0)] public float F;
            [FieldOffset(0)] public uint U;
        }

        private sealed class ClientSlot
        {
            public readonly NamedPipeServerStream Pipe;
            public readonly byte[] SendBuf = new byte[PacketSize];
            public int WritePending;
            public int Closed;

            public ClientSlot(NamedPipeServerStream pipe)
            {
                Pipe = pipe;
            }
        }

        private readonly string _pipeName;
        private readonly object _lock = new object();
        private readonly List<ClientSlot> _clients = new List<ClientSlot>(MaxClients);
        private readonly byte[] _packet = new byte[PacketSize];
        private NamedPipeServerStream _listenerPipe;
        private bool _acceptPending;
        private volatile bool _disposed;
        private volatile int _clientCount;
        private uint _frameCounter;

        public string PipeName { get { return _pipeName; } }
        public int ConnectedClients { get { return _clientCount; } }

        public MusicVisPipeServer() : this(DefaultPipeName)
        {
        }

        public MusicVisPipeServer(string pipeName)
        {
            _pipeName = string.IsNullOrEmpty(pipeName) ? DefaultPipeName : pipeName;
            // Fixed Magic header "PSMD" + Version 1
            _packet[0] = (byte)'P';
            _packet[1] = (byte)'S';
            _packet[2] = (byte)'M';
            _packet[3] = (byte)'D';
            WriteUInt32LE(_packet, 4, ProtocolVersion);
            EnsureListener();
        }

        private void EnsureListener()
        {
            lock (_lock)
            {
                if (_disposed || _acceptPending || _clients.Count >= MaxClients)
                {
                    return;
                }

                NamedPipeServerStream pipe = null;
                try
                {
                    pipe = new NamedPipeServerStream(
                        _pipeName,
                        PipeDirection.Out,
                        MaxClients,
                        PipeTransmissionMode.Byte,
                        PipeOptions.Asynchronous,
                        0,
                        PacketSize * 4);
                    _listenerPipe = pipe;
                    _acceptPending = true;
                    pipe.BeginWaitForConnection(OnClientConnected, pipe);
                }
                catch
                {
                    _acceptPending = false;
                    _listenerPipe = null;
                    if (pipe != null)
                    {
                        try { pipe.Dispose(); } catch { }
                    }
                }
            }
        }

        private void OnClientConnected(IAsyncResult ar)
        {
            NamedPipeServerStream pipe = ar.AsyncState as NamedPipeServerStream;
            if (pipe == null) return;

            bool accepted = false;
            lock (_lock)
            {
                if (_listenerPipe == pipe)
                {
                    _listenerPipe = null;
                    _acceptPending = false;
                }

                if (_disposed)
                {
                    try { pipe.Dispose(); } catch { }
                    return;
                }

                try
                {
                    pipe.EndWaitForConnection(ar);
                    if (_clients.Count < MaxClients)
                    {
                        _clients.Add(new ClientSlot(pipe));
                        _clientCount = _clients.Count;
                        accepted = true;
                    }
                }
                catch
                {
                    accepted = false;
                }
            }

            if (!accepted)
            {
                try { pipe.Dispose(); } catch { }
            }

            EnsureListener();
        }

        private void RemoveClient(ClientSlot slot)
        {
            if (Interlocked.Exchange(ref slot.Closed, 1) != 0)
            {
                return;
            }

            try { slot.Pipe.Dispose(); } catch { }

            lock (_lock)
            {
                _clients.Remove(slot);
                _clientCount = _clients.Count;
            }

            EnsureListener();
        }

        private void OnWriteComplete(IAsyncResult ar)
        {
            ClientSlot slot = ar.AsyncState as ClientSlot;
            if (slot == null) return;

            try
            {
                slot.Pipe.EndWrite(ar);
                Interlocked.Exchange(ref slot.WritePending, 0);
            }
            catch
            {
                Interlocked.Exchange(ref slot.WritePending, 0);
                RemoveClient(slot);
            }
        }

        /// <summary>
        /// Zero-allocation frame publisher. If no client is connected, clears
        /// one-shot triggers and returns immediately without building a packet.
        /// </summary>
        public void PublishFrame(
            Ym2612 ym,
            Sn76489 psg,
            WaveOutAudio audio,
            bool isPal,
            bool romLoaded,
            bool paused)
        {
            if (_disposed || _clientCount == 0 || ym == null || psg == null)
            {
                if (ym != null) ym.ClearVisTriggers();
                if (psg != null) psg.ClearVisTriggers();
                return;
            }

            _frameCounter++;

            byte[] pkt = _packet;
            // Clear dynamic payload (keep 0x00..0x07 Magic + Version)
            Array.Clear(pkt, 8, PacketSize - 8);

            WriteUInt32LE(pkt, 0x08, _frameCounter);

            bool mutedAll = (audio != null) && audio.Muted;
            float mVolF = (audio != null) ? audio.MasterVolume : 1.0f;
            if (mVolF < 0.0f) mVolF = 0.0f; else if (mVolF > 1.0f) mVolF = 1.0f;
            byte masterVol = mutedAll ? (byte)0 : (byte)(mVolF * 255.0f + 0.5f);

            int globalFlags = 0;
            if (isPal) globalFlags |= 0x01;
            if (ym.IsDacEnabled) globalFlags |= 0x02;
            if (ym.IsCh3SpecialMode) globalFlags |= 0x04;
            if (ym.IsLfoEnabled) globalFlags |= 0x08;
            if (mutedAll) globalFlags |= 0x10;
            if (romLoaded) globalFlags |= 0x20;
            if (paused) globalFlags |= 0x40;

            ushort activeMask = 0;
            ushort triggerMask = 0;
            ushort muteMask = 0;
            byte ymPeakL = 0;
            byte ymPeakR = 0;
            byte psgPeak = 0;

            // YM2612: 6 channels @ 0x20..0x7F (16 bytes each)
            for (int c = 0; c < 6; c++)
            {
                float freqHz;
                ushort period;
                byte volL, volR, pan, active, trigger, algo, fb, chFlags;
                ym.GetVisChannelData(c, out freqHz, out period, out volL, out volR, out pan, out active, out trigger, out algo, out fb, out chFlags);

                byte vol = (volL >= volR) ? volL : volR;
                if (paused || mutedAll) trigger = 0;
                if (volL > ymPeakL) ymPeakL = volL;
                if (volR > ymPeakR) ymPeakR = volR;
                if (active != 0) activeMask |= (ushort)(1 << c);
                if (trigger != 0) triggerMask |= (ushort)(1 << c);
                if ((chFlags & 0x04) != 0) muteMask |= (ushort)(1 << c);

                int off = 0x20 + (c * 16);
                WriteFloatLE(pkt, off + 0x00, freqHz);
                WriteUInt16LE(pkt, off + 0x04, period);
                pkt[off + 0x06] = vol;
                pkt[off + 0x07] = active;
                pkt[off + 0x08] = trigger;
                pkt[off + 0x09] = volL;
                pkt[off + 0x0A] = volR;
                pkt[off + 0x0B] = pan;
                pkt[off + 0x0C] = algo;
                pkt[off + 0x0D] = fb;
                pkt[off + 0x0E] = chFlags;
                pkt[off + 0x0F] = 0;
            }

            // SN76489 PSG: 4 channels @ 0x80..0xBF (16 bytes each)
            for (int c = 0; c < 4; c++)
            {
                float freqHz;
                ushort period;
                byte vol, volReg, active, trigger, noiseMode, chFlags;
                psg.GetVisChannelData(c, out freqHz, out period, out vol, out volReg, out active, out trigger, out noiseMode, out chFlags);

                if (paused || mutedAll) trigger = 0;
                if (vol > psgPeak) psgPeak = vol;
                if (active != 0) activeMask |= (ushort)(1 << (6 + c));
                if (trigger != 0) triggerMask |= (ushort)(1 << (6 + c));
                if ((chFlags & 0x04) != 0) muteMask |= (ushort)(1 << (6 + c));

                int off = 0x80 + (c * 16);
                WriteFloatLE(pkt, off + 0x00, freqHz);
                WriteUInt16LE(pkt, off + 0x04, period);
                pkt[off + 0x06] = vol;
                pkt[off + 0x07] = active;
                pkt[off + 0x08] = trigger;
                pkt[off + 0x09] = volReg;
                pkt[off + 0x0A] = noiseMode;
                pkt[off + 0x0B] = chFlags;
                // +0x0C..+0x0F already zero
            }

            // Global Header fields
            pkt[0x0C] = (byte)globalFlags;
            pkt[0x0D] = masterVol;
            WriteUInt16LE(pkt, 0x0E, activeMask);
            pkt[0x10] = (byte)(ym.LfoFreqIdx & 0x07);
            pkt[0x11] = ym.DacData;
            pkt[0x12] = psg.NoiseCtrlReg;
            pkt[0x13] = 0;
            pkt[0x14] = ymPeakL;
            pkt[0x15] = ymPeakR;
            pkt[0x16] = psgPeak;
            pkt[0x17] = 0;
            WriteUInt16LE(pkt, 0x18, triggerMask);
            WriteUInt16LE(pkt, 0x1A, muteMask);

            // Dispatch asynchronously to all connected clients (drop frame if client is slow)
            ClientSlot[] snapshot;
            lock (_lock)
            {
                if (_clients.Count == 0) return;
                snapshot = _clients.ToArray();
            }

            for (int i = 0; i < snapshot.Length; i++)
            {
                ClientSlot slot = snapshot[i];
                if (Volatile.Read(ref slot.Closed) != 0) continue;
                if (Interlocked.CompareExchange(ref slot.WritePending, 1, 0) != 0)
                {
                    // Slow reader: drop frame rather than stalling the emulator loop
                    continue;
                }

                try
                {
                    if (!slot.Pipe.IsConnected)
                    {
                        Interlocked.Exchange(ref slot.WritePending, 0);
                        RemoveClient(slot);
                        continue;
                    }
                    Buffer.BlockCopy(pkt, 0, slot.SendBuf, 0, PacketSize);
                    slot.Pipe.BeginWrite(slot.SendBuf, 0, PacketSize, OnWriteComplete, slot);
                }
                catch
                {
                    Interlocked.Exchange(ref slot.WritePending, 0);
                    RemoveClient(slot);
                }
            }
        }

        private static void WriteUInt16LE(byte[] buf, int off, ushort val)
        {
            buf[off] = (byte)(val & 0xFF);
            buf[off + 1] = (byte)((val >> 8) & 0xFF);
        }

        private static void WriteUInt32LE(byte[] buf, int off, uint val)
        {
            buf[off] = (byte)(val & 0xFF);
            buf[off + 1] = (byte)((val >> 8) & 0xFF);
            buf[off + 2] = (byte)((val >> 16) & 0xFF);
            buf[off + 3] = (byte)((val >> 24) & 0xFF);
        }

        private static void WriteFloatLE(byte[] buf, int off, float val)
        {
            FloatBits fb = new FloatBits();
            fb.F = val;
            WriteUInt32LE(buf, off, fb.U);
        }

        public const byte FlagShutdown = 0x80;

        public void Dispose()
        {
            List<ClientSlot> toClose;
            NamedPipeServerStream listener;
            lock (_lock)
            {
                if (_disposed) return;
                _disposed = true;
                listener = _listenerPipe;
                _listenerPipe = null;
                _acceptPending = false;
                toClose = new List<ClientSlot>(_clients);
                _clients.Clear();
                _clientCount = 0;
            }

            if (listener != null)
            {
                try { listener.Dispose(); } catch { }
            }

            if (toClose.Count == 0) return;

            // Build final 256-byte shutdown packet ("PSMD", Version 1, Flags = 0x80)
            byte[] shutdownPkt = new byte[PacketSize];
            shutdownPkt[0] = (byte)'P';
            shutdownPkt[1] = (byte)'S';
            shutdownPkt[2] = (byte)'M';
            shutdownPkt[3] = (byte)'D';
            WriteUInt32LE(shutdownPkt, 4, ProtocolVersion);
            WriteUInt32LE(shutdownPkt, 8, _frameCounter + 1u);
            shutdownPkt[0x0C] = FlagShutdown;

            Thread[] senders = new Thread[toClose.Count];
            for (int i = 0; i < toClose.Count; i++)
            {
                ClientSlot slot = toClose[i];
                Interlocked.Exchange(ref slot.Closed, 1);
                Thread t = new Thread(delegate()
                {
                    try
                    {
                        if (slot.Pipe.IsConnected)
                        {
                            // Wait briefly if an async frame write is still finishing
                            int waited = 0;
                            while (Volatile.Read(ref slot.WritePending) != 0 && waited < 40)
                            {
                                Thread.Sleep(2);
                                waited += 2;
                            }
                            if (Volatile.Read(ref slot.WritePending) == 0 && slot.Pipe.IsConnected)
                            {
                                slot.Pipe.Write(shutdownPkt, 0, PacketSize);
                                slot.Pipe.Flush();
                            }
                        }
                    }
                    catch { }
                    finally
                    {
                        try { slot.Pipe.Dispose(); } catch { }
                    }
                });
                t.IsBackground = true;
                senders[i] = t;
                t.Start();
            }

            // Bounded wait so hung clients never block emulator exit
            for (int i = 0; i < senders.Length; i++)
            {
                try { senders[i].Join(120); } catch { }
            }
        }
    }
}
