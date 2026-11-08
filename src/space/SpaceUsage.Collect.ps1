<#
    "What's using space": reads the size of every folder on a drive. Background runspace, read-only.

    A folder's directory listing already holds the size of each file, so no file has to be opened. The walk asks
    Windows for those listings directly (FindFirstFileEx with its fastest options) on 4 threads and adds the sizes
    up afterwards, from the deepest folders to the top. PowerShell itself would be many times slower at this, so
    this small part is compiled by Windows (Add-Type), like the other native helpers.

      - Junctions and symbolic links are never followed (they lead to folders counted elsewhere, or off the drive).
        OneDrive's cloud folders are reparse points too, but real folders: those are walked.
      - Files that are only in the cloud take no disk space, so they count as 0.
      - A folder that cannot be read is counted in Skipped and the walk goes on.
#>

$script:FolderScannerCode = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace PcScanner {
    public sealed class FolderNode {
        public string Name;
        public FolderNode Parent;
        public int Depth;
        public long Bytes;         // this folder with everything in it
        public long OwnBytes;      // the files directly in this folder
        public bool Skipped;       // could not be read
        public List<FolderNode> Children = new List<FolderNode>();
        public string FullPath {
            get {
                if (Parent == null) return Name;
                string parent = Parent.FullPath;
                return parent.EndsWith("\\") ? parent + Name : parent + "\\" + Name;
            }
        }
    }

    public sealed class FolderScanner {
        const uint Directory = 0x10, ReparsePoint = 0x400;
        const uint Offline = 0x1000, RecallOnOpen = 0x40000, RecallOnDataAccess = 0x400000;
        const uint TagMountPoint = 0xA0000003, TagSymlink = 0xA000000C;
        const int ErrorFileNotFound = 2, BasicInfo = 1, LargeFetch = 2, NameMatch = 0;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct FindData {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
            public uint SizeHigh, SizeLow, Reserved0, Reserved1;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string ShortName;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr FindFirstFileExW(string path, int level, out FindData data, int search, IntPtr filter, int flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool FindNextFileW(IntPtr handle, out FindData data);
        [DllImport("kernel32.dll")]
        static extern bool FindClose(IntPtr handle);

        static readonly IntPtr Invalid = new IntPtr(-1);
        readonly ConcurrentStack<FolderNode> work = new ConcurrentStack<FolderNode>();
        readonly ConcurrentBag<FolderNode> all = new ConcurrentBag<FolderNode>();
        long pending;
        volatile bool cancel;

        public long Files, Folders, Bytes, SkippedFolders, Links, CloudFiles;
        public bool Cancelled { get { return cancel; } }
        public string Error;

        public void Cancel() { cancel = true; }

        public FolderNode Scan(string root) {
            FolderNode top = new FolderNode { Name = root };
            pending = 1;
            work.Push(top);
            int count = Math.Min(4, Environment.ProcessorCount);
            Thread[] threads = new Thread[count];
            for (int i = 0; i < count; i++) {
                threads[i] = new Thread(Worker) { IsBackground = true };
                threads[i].Start();
            }
            foreach (Thread t in threads) t.Join();
            FolderNode[] nodes = all.ToArray();
            int[] depths = new int[nodes.Length];
            for (int i = 0; i < nodes.Length; i++) depths[i] = -nodes[i].Depth;
            Array.Sort(depths, nodes);                       // deepest first, so a parent adds finished children
            foreach (FolderNode node in nodes) {
                node.Bytes += node.OwnBytes;
                if (node.Parent != null) node.Parent.Bytes += node.Bytes;
            }
            return top;
        }

        void Worker() {
            try {
                while (!cancel && Interlocked.Read(ref pending) > 0) {
                    FolderNode node;
                    if (!work.TryPop(out node)) { Thread.Sleep(1); continue; }
                    try { Visit(node); }
                    finally { Interlocked.Decrement(ref pending); }
                }
            }
            catch (Exception e) { Error = e.GetType().Name; cancel = true; }
        }

        void Visit(FolderNode node) {
            all.Add(node);
            Interlocked.Increment(ref Folders);
            FindData data;
            string path = node.FullPath;
            string pattern = "\\\\?\\" + (path.EndsWith("\\") ? path : path + "\\") + "*";
            IntPtr handle = FindFirstFileExW(pattern, BasicInfo, out data, NameMatch, IntPtr.Zero, LargeFetch);
            if (handle == Invalid) {
                if (Marshal.GetLastWin32Error() != ErrorFileNotFound) {
                    node.Skipped = true;
                    Interlocked.Increment(ref SkippedFolders);
                }
                return;
            }
            long own = 0, files = 0;
            try {
                do {
                    if ((data.Attributes & Directory) != 0) {
                        if (data.Name == "." || data.Name == "..") continue;
                        if ((data.Attributes & ReparsePoint) != 0 && (data.Reserved0 == TagMountPoint || data.Reserved0 == TagSymlink)) {
                            Interlocked.Increment(ref Links);
                            continue;
                        }
                        FolderNode child = new FolderNode { Name = data.Name, Parent = node, Depth = node.Depth + 1 };
                        node.Children.Add(child);
                        Interlocked.Increment(ref pending);
                        work.Push(child);
                    }
                    else {
                        files++;
                        if ((data.Attributes & (Offline | RecallOnOpen | RecallOnDataAccess)) != 0) { Interlocked.Increment(ref CloudFiles); continue; }
                        own += ((long)data.SizeHigh << 32) | data.SizeLow;
                    }
                } while (!cancel && FindNextFileW(handle, out data));
            }
            finally { FindClose(handle); }
            node.OwnBytes = own;
            Interlocked.Add(ref Files, files);
            Interlocked.Add(ref Bytes, own);
        }
    }
}
'@

# $State (a synchronized hashtable) gets the running scanner, so the window can show progress and cancel it.
function Get-FolderSizeTree {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][hashtable]$State)
    if (-not ('PcScanner.FolderScanner' -as [type])) { Add-Type -TypeDefinition $script:FolderScannerCode -ErrorAction Stop }
    $scanner = New-Object PcScanner.FolderScanner
    $State.Scanner = $scanner
    if ($State.CancelRequested) { $scanner.Cancel() }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $tree = $scanner.Scan($Root)
    [pscustomobject]@{
        Root = $tree; Files = $scanner.Files; Folders = $scanner.Folders; Skipped = $scanner.SkippedFolders
        Links = $scanner.Links; CloudFiles = $scanner.CloudFiles; Cancelled = $scanner.Cancelled; Error = $scanner.Error
        Ms = $clock.ElapsedMilliseconds
    }
}
