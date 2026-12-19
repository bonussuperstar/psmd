using System;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace Psmd.Core
{
    public class RomInfo
    {
        public string FilePath { get; set; }
        public string FileName { get; set; }
        public string ConsoleName { get; set; }
        public string DomesticTitle { get; set; }
        public string OverseasTitle { get; set; }
        public string SerialNumber { get; set; }
        public string Region { get; set; }
        public int RomSize { get; set; }
        public bool HasSram { get; set; }
        public uint SramStart { get; set; }
        public uint SramEnd { get; set; }
        public bool WasSmdDeinterleaved { get; set; }
        public ushort HeaderChecksum { get; set; }
        public ushort ComputedChecksum { get; set; }
        public bool IsPalPreferred { get; set; }
        public bool IsJapanesePreferred { get; set; }
    }

    public static class RomLoader
    {
        private static readonly string[] ZipRomExtensions = new string[]
        {
            ".bin", ".md", ".gen", ".smd", ".rom", ".sgd"
        };

        private static bool HasRomExtension(string fileName)
        {
            string ext = Path.GetExtension(fileName ?? "");
            for (int i = 0; i < ZipRomExtensions.Length; i++)
            {
                if (ext.Equals(ZipRomExtensions[i], StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            return false;
        }

        public static byte[] LoadRom(string path, out RomInfo info)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path))
                throw new FileNotFoundException("ROM file not found.", path);

            if (Path.GetExtension(path).Equals(".zip", StringComparison.OrdinalIgnoreCase))
            {
                return LoadRomFromZip(path, out info);
            }

            byte[] raw = File.ReadAllBytes(path);
            if (raw.Length >= 4 && raw[0] == 0x50 && raw[1] == 0x4B && raw[2] == 0x03 && raw[3] == 0x04)
            {
                return LoadRomFromZip(path, out info);
            }

            return ParseRomBytes(raw, path, out info);
        }

        private static byte[] LoadRomFromZip(string zipPath, out RomInfo info)
        {
            using (ZipArchive archive = ZipFile.OpenRead(zipPath))
            {
                ZipArchiveEntry chosen = null;
                ZipArchiveEntry fallback = null;

                foreach (ZipArchiveEntry entry in archive.Entries)
                {
                    if (string.IsNullOrEmpty(entry.Name) || entry.Length < 512)
                        continue;

                    if (HasRomExtension(entry.Name))
                    {
                        chosen = entry;
                        break; // Pick the first matching ROM inside the archive
                    }

                    if (fallback == null)
                    {
                        fallback = entry;
                    }
                }

                if (chosen == null) chosen = fallback;
                if (chosen == null)
                    throw new InvalidDataException("No valid Mega Drive ROM found inside ZIP archive.");

                byte[] raw;
                using (Stream entryStream = chosen.Open())
                using (MemoryStream ms = new MemoryStream())
                {
                    entryStream.CopyTo(ms);
                    raw = ms.ToArray();
                }

                byte[] parsed = ParseRomBytes(raw, chosen.Name, out info);
                info.FilePath = zipPath;
                info.FileName = string.Format("{0} ({1})", Path.GetFileName(chosen.Name), Path.GetFileName(zipPath));
                return parsed;
            }
        }

        public static byte[] ParseRomBytes(byte[] raw, string path, out RomInfo info)
        {
            if (raw == null || raw.Length < 512)
                throw new InvalidDataException("ROM file is too small to be a valid Mega Drive image.");

            bool smd = false;
            byte[] data = raw;

            // Detect Super Magic Drive (.smd) interleaved format:
            // 512-byte header followed by 16384-byte interleaved blocks, or header bytes [8]==0xAA, [9]==0xBB
            if ((raw.Length % 16384) == 512)
            {
                if ((raw[8] == 0xAA && raw[9] == 0xBB) ||
                    Path.GetExtension(path ?? "").Equals(".smd", StringComparison.OrdinalIgnoreCase))
                {
                    smd = true;
                    data = DeinterleaveSmd(raw);
                }
            }

            // Ensure even size and at least 64KB aligned or padded safely
            if ((data.Length & 1) != 0)
            {
                byte[] padded = new byte[data.Length + 1];
                Buffer.BlockCopy(data, 0, padded, 0, data.Length);
                data = padded;
            }

            info = ParseHeader(data, path, smd);
            return data;
        }

        private static byte[] DeinterleaveSmd(byte[] raw)
        {
            int bodyLen = raw.Length - 512;
            int blocks = bodyLen / 16384;
            byte[] dst = new byte[blocks * 16384];

            for (int b = 0; b < blocks; b++)
            {
                int srcBase = 512 + b * 16384;
                int dstBase = b * 16384;
                for (int i = 0; i < 8192; i++)
                {
                    // First 8KB of block = odd bytes; second 8KB = even bytes
                    dst[dstBase + (i * 2) + 1] = raw[srcBase + i];
                    dst[dstBase + (i * 2)] = raw[srcBase + 8192 + i];
                }
            }
            return dst;
        }

        public static RomInfo ParseHeader(byte[] data, string path, bool wasSmd)
        {
            RomInfo info = new RomInfo();
            info.FilePath = path ?? "";
            info.FileName = string.IsNullOrEmpty(path) ? "BuiltInDemo.bin" : Path.GetFileName(path);
            info.RomSize = data.Length;
            info.WasSmdDeinterleaved = wasSmd;

            info.ConsoleName = ReadAscii(data, 0x100, 16);
            info.DomesticTitle = ReadAscii(data, 0x120, 48);
            info.OverseasTitle = ReadAscii(data, 0x150, 48);
            info.SerialNumber = ReadAscii(data, 0x180, 14);
            info.HeaderChecksum = (ushort)((data[0x18E] << 8) | data[0x18F]);

            // SRAM info at 0x1B0..0x1BF ('RA' marker)
            if (data.Length >= 0x1C0 && data[0x1B0] == (byte)'R' && data[0x1B1] == (byte)'A')
            {
                info.HasSram = true;
                info.SramStart = ReadBE32(data, 0x1B4);
                info.SramEnd = ReadBE32(data, 0x1B8);
            }

            string regionStr = ReadAscii(data, 0x1F0, 16);
            info.Region = string.IsNullOrEmpty(regionStr) ? "U" : regionStr;
            string rUpper = info.Region.ToUpperInvariant().Trim();
            bool hasJ = rUpper.Contains("J");
            bool hasU = rUpper.Contains("U");
            bool hasE = rUpper.Contains("E");
            if (!hasJ && !hasU && !hasE && rUpper.Length >= 1)
            {
                // Older Mega Drive headers use a single hex character bitmask: bit0=J(1), bit2=U(4), bit3=E(8)
                char c0 = rUpper[0];
                int mask = (c0 >= '0' && c0 <= '9') ? (c0 - '0') : (c0 >= 'A' && c0 <= 'F') ? (10 + c0 - 'A') : -1;
                if (mask >= 0)
                {
                    hasJ = (mask & 0x01) != 0;
                    hasU = (mask & 0x04) != 0;
                    hasE = (mask & 0x08) != 0;
                }
            }
            // Prefer PAL only if E is present and neither U nor J is present
            info.IsPalPreferred = hasE && !hasU && !hasJ;
            // Prefer Japanese only if J is present and neither U nor E is present
            info.IsJapanesePreferred = hasJ && !hasU && !hasE;

            uint sum = 0;
            int limit = data.Length & ~1;
            for (int i = 0x200; i < limit; i += 2)
            {
                sum += (uint)((data[i] << 8) | data[i + 1]);
            }
            info.ComputedChecksum = (ushort)(sum & 0xFFFF);

            return info;
        }

        private static string ReadAscii(byte[] data, int offset, int length)
        {
            if (offset + length > data.Length) return "";
            StringBuilder sb = new StringBuilder(length);
            for (int i = 0; i < length; i++)
            {
                byte b = data[offset + i];
                if (b >= 32 && b < 127)
                    sb.Append((char)b);
                else if (b == 0)
                    sb.Append(' ');
            }
            return CollapseSpaces(sb.ToString().Trim());
        }

        private static string CollapseSpaces(string s)
        {
            StringBuilder sb = new StringBuilder(s.Length);
            bool prevSpace = false;
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == ' ')
                {
                    if (!prevSpace) sb.Append(' ');
                    prevSpace = true;
                }
                else
                {
                    sb.Append(c);
                    prevSpace = false;
                }
            }
            return sb.ToString();
        }

        private static uint ReadBE32(byte[] d, int off)
        {
            return ((uint)d[off] << 24) | ((uint)d[off + 1] << 16) | ((uint)d[off + 2] << 8) | d[off + 3];
        }
    }
}
