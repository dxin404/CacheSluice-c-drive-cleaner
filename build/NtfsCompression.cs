using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;

namespace CacheSluice
{
    /// <summary>Snapshot of NTFS compression state and on-disk usage for one path.</summary>
    public sealed class CompressionInfo
    {
        public string Path;
        public bool Exists;
        public bool IsDirectory;
        public bool IsCompressed;
        public bool IsEncrypted;
        public bool IsSparse;
        public bool IsReadOnly;
        public long LogicalSize;
        public long OnDiskBytes;
        public int ErrorCode;
        public string Error;
    }

    /// <summary>Result of setting the NTFS compression attribute on one file or directory.</summary>
    public sealed class CompressionOpResult
    {
        public bool Ok;
        public string Path;
        public string Status; // compressed | decompressed | already-compressed | already-uncompressed | skipped | failed
        public bool Changed;
        public long BeforeBytes;
        public long AfterBytes;
        public long SavedBytes; // BeforeBytes - AfterBytes (positive = used less space on disk)
        public int ErrorCode;
        public string Error;
    }

    /// <summary>
    /// In-process NTFS transparent compression helper (FSCTL_SET_COMPRESSION).
    /// Adds no dependencies and starts no external processes. Only the compression
    /// attribute is changed; file contents are never rewritten by this code.
    /// </summary>
    public static class NtfsCompression
    {
        private const uint FSCTL_SET_COMPRESSION = 0x0009C040;
        private const uint GENERIC_READ = 0x80000000;
        private const uint GENERIC_WRITE = 0x40000000;
        private const uint FILE_SHARE_READ = 0x1;
        private const uint FILE_SHARE_WRITE = 0x2;
        private const uint FILE_SHARE_DELETE = 0x4;
        internal const uint OPEN_EXISTING = 3;
        private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
        private const ushort COMPRESSION_FORMAT_NONE = 0;
        private const ushort COMPRESSION_FORMAT_DEFAULT = 1;
        private const uint INVALID_FILE_ATTRIBUTES = 0xFFFFFFFF;
        private const uint FILE_ATTRIBUTE_READONLY = 0x1;
        private const uint FILE_ATTRIBUTE_DIRECTORY = 0x10;
        private const uint FILE_ATTRIBUTE_SPARSE_FILE = 0x200;
        private const uint FILE_ATTRIBUTE_COMPRESSED = 0x800;
        private const uint FILE_ATTRIBUTE_ENCRYPTED = 0x4000;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetFileAttributesW(string lpFileName);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetCompressedFileSizeW(string lpFileName, out uint lpFileSizeHigh);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode,
            IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(IntPtr hDevice, uint dwIoControlCode,
            ref ushort lpInBuffer, uint nInBufferSize, IntPtr lpOutBuffer, uint nOutBufferSize,
            out uint lpBytesReturned, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr hObject);

        private static string ExtendedPath(string path)
        {
            if (string.IsNullOrEmpty(path)) return path;
            if (path.StartsWith(@"\\?\")) return path;
            string full;
            try { full = System.IO.Path.GetFullPath(path); } catch { full = path; }
            if (full.StartsWith(@"\\")) return @"\\?\UNC\" + full.Substring(2);
            if (full.Length >= 240) return @"\\?\" + full;
            return full;
        }

        private static string DescribeError(int code)
        {
            switch (code)
            {
                case 0: return "";
                case 1: return "target volume does not support compression (NTFS only)";
                case 2: return "file not found";
                case 3: return "path not found";
                case 5: return "access denied";
                case 19: return "write protected";
                case 32: return "sharing violation (file is in use)";
                case 50: return "operation not supported";
                case 87: return "invalid parameter";
                case 1224: return "user-mapped section open";
                default:
                    try { return new Win32Exception(code).Message; } catch { return "win32 error " + code; }
            }
        }

        /// <summary>Query attributes, logical size and actual bytes used on disk.</summary>
        public static CompressionInfo Query(string path)
        {
            CompressionInfo info = new CompressionInfo();
            info.Path = path;
            if (string.IsNullOrEmpty(path))
            {
                info.ErrorCode = 3; info.Error = "invalid path";
                return info;
            }
            uint attrs = GetFileAttributesW(ExtendedPath(path));
            if (attrs == INVALID_FILE_ATTRIBUTES)
            {
                info.ErrorCode = Marshal.GetLastWin32Error();
                info.Error = DescribeError(info.ErrorCode);
                return info;
            }
            info.Exists = true;
            info.IsDirectory = (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
            info.IsCompressed = (attrs & FILE_ATTRIBUTE_COMPRESSED) != 0;
            info.IsEncrypted = (attrs & FILE_ATTRIBUTE_ENCRYPTED) != 0;
            info.IsSparse = (attrs & FILE_ATTRIBUTE_SPARSE_FILE) != 0;
            info.IsReadOnly = (attrs & FILE_ATTRIBUTE_READONLY) != 0;
            if (!info.IsDirectory)
            {
                try { info.LogicalSize = new FileInfo(path).Length; } catch { info.LogicalSize = 0; }
                uint high;
                uint low = GetCompressedFileSizeW(ExtendedPath(path), out high);
                if (low == INVALID_FILE_SIZE_MARKER)
                {
                    int err = Marshal.GetLastWin32Error();
                    if (err != 0)
                    {
                        info.ErrorCode = err; info.Error = DescribeError(err);
                        info.OnDiskBytes = -1;
                        return info;
                    }
                }
                info.OnDiskBytes = (long)((((ulong)high) << 32) | low);
            }
            return info;
        }

        private const uint INVALID_FILE_SIZE_MARKER = 0xFFFFFFFF;

        /// <summary>
        /// Set (compress=true) or clear (compress=false) the NTFS compression attribute.
        /// Only the attribute is changed; applications keep reading/writing the same path.
        /// Encrypted/sparse/empty files are skipped for compression; already-compressed
        /// and already-uncompressed files are reported without touching the disk.
        /// </summary>
        public static CompressionOpResult SetCompression(string path, bool compress)
        {
            CompressionOpResult res = new CompressionOpResult();
            res.Path = path;
            res.Status = "failed";
            CompressionInfo before = Query(path);
            if (!before.Exists)
            {
                res.ErrorCode = before.ErrorCode == 0 ? 2 : before.ErrorCode;
                res.Error = string.IsNullOrEmpty(before.Error) ? "file or directory not found" : before.Error;
                return res;
            }
            res.BeforeBytes = before.OnDiskBytes;
            res.AfterBytes = before.OnDiskBytes;
            if (compress)
            {
                if (before.IsCompressed)
                {
                    res.Ok = true; res.Status = "already-compressed";
                    return res;
                }
                if (before.IsEncrypted)
                {
                    res.Status = "skipped"; res.Error = "EFS encrypted file is not compressed";
                    return res;
                }
                if (before.IsSparse)
                {
                    res.Status = "skipped"; res.Error = "sparse file is not compressed";
                    return res;
                }
                if (!before.IsDirectory && before.LogicalSize == 0)
                {
                    res.Status = "skipped"; res.Error = "empty file has nothing to compress";
                    return res;
                }
            }
            else
            {
                if (!before.IsCompressed)
                {
                    res.Ok = true; res.Status = "already-uncompressed";
                    return res;
                }
            }

            IntPtr h = CreateFileW(ExtendedPath(path), GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, IntPtr.Zero);
            if (h == new IntPtr(-1))
            {
                int err = Marshal.GetLastWin32Error();
                res.ErrorCode = err;
                res.Error = DescribeError(err);
                return res;
            }
            try
            {
                ushort fmt = compress ? COMPRESSION_FORMAT_DEFAULT : COMPRESSION_FORMAT_NONE;
                uint returned;
                bool ok = DeviceIoControl(h, FSCTL_SET_COMPRESSION, ref fmt, (uint)sizeof(ushort),
                    IntPtr.Zero, 0, out returned, IntPtr.Zero);
                if (!ok)
                {
                    int err = Marshal.GetLastWin32Error();
                    res.ErrorCode = err;
                    res.Error = DescribeError(err);
                    return res;
                }
            }
            finally
            {
                CloseHandle(h);
            }

            CompressionInfo after = Query(path);
            if (!after.Exists)
            {
                res.Status = "failed";
                res.Error = "path disappeared after setting compression";
                res.ErrorCode = after.ErrorCode;
                return res;
            }
            res.AfterBytes = after.OnDiskBytes;
            res.SavedBytes = res.BeforeBytes - res.AfterBytes;
            bool changed = (after.IsCompressed != before.IsCompressed);
            if (after.IsCompressed != compress)
            {
                // The IOCTL succeeded but the attribute did not change as requested.
                res.Status = "failed";
                res.Error = "compression attribute did not change";
                return res;
            }
            res.Ok = true;
            res.Changed = changed;
            res.Status = compress ? "compressed" : "decompressed";
            return res;
        }
    }
}
