using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Diskmap;

public readonly record struct Identity(uint Volume, ulong Index);

public sealed class Entry(string name, bool directory, Entry? parent = null)
{
    public readonly string Name = name;
    public readonly bool Directory = directory;
    public readonly Entry? Parent = parent;
    public string Path => Parent == null ? Name : System.IO.Path.Combine(Parent.Path, Name);
    public readonly List<Entry>? Children = directory ? new() : null;
    public DateTime Modified;
    public long Bytes, Logical;
    public Identity Id;
    public bool Incomplete;
    public Entry? Child(string name) => Children?.Find(c => c.Name.Equals(name, StringComparison.OrdinalIgnoreCase));
    public IEnumerable<Entry> Walk()
    {
        var stack = new Stack<Entry>();
        stack.Push(this);
        while (stack.TryPop(out var e))
        {
            yield return e;
            if (e.Children == null) continue;
            for (var i = e.Children.Count - 1; i >= 0; --i) stack.Push(e.Children[i]);
        }
    }

    public void Aggregate()
    {
        if (Children == null) return;
        Bytes = Logical = 0;
        foreach (var e in Children)
        {
            Bytes += e.Bytes;
            Logical += e.Logical;
            Incomplete |= e.Incomplete;
            if (Modified < e.Modified) Modified = e.Modified;
        }
        Children.Sort((a, b) => a.Bytes == b.Bytes ? string.CompareOrdinal(a.Name, b.Name) : b.Bytes.CompareTo(a.Bytes));
    }
}

public static class NativeSize
{
    [StructLayout(LayoutKind.Sequential)]
    struct Info
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Creation, Access, Write;
        public uint Volume, High, Low, Links, IndexHigh, IndexLow;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Standard { public long Allocation, Length; public uint Links; public byte Pending, Directory; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string path, uint access, uint share, nint security, uint mode, uint flags, nint template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle h, out Info info);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandleEx(SafeFileHandle h, int kind, out Standard info, uint size);

    public static bool Skip(FileAttributes attr) =>
        (attr & (FileAttributes.ReparsePoint | FileAttributes.Offline | (FileAttributes)0x440000)) != 0;

    public static (Identity id, long bytes, long logical, uint links) Read(string path)
    {
        if (!OperatingSystem.IsWindows()) return (default, new FileInfo(path).Length, new FileInfo(path).Length, 1);
        // Metadata only. Open the reparse point itself, never its target.
        var full = Path.GetFullPath(path);
        if (!full.StartsWith(@"\\?\"))
            full = full.StartsWith(@"\\") ? @"\\?\UNC\" + full[2..] : @"\\?\" + full;
        using var h = CreateFileW(full, 0x80, 7, 0, 3, 0x02200000, 0);
        if (h.IsInvalid || !GetFileInformationByHandle(h, out var i) ||
            !GetFileInformationByHandleEx(h, 1, out var s, (uint)Marshal.SizeOf<Standard>()))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        if (Skip((FileAttributes)i.Attributes)) throw new IOException("Skipped link or cloud item");
        return (new Identity(i.Volume, ((ulong)i.IndexHigh << 32) | i.IndexLow), s.Allocation, s.Length, i.Links);
    }
}

public sealed class Scan
{
    public readonly List<string> Issues = new();
    public int Files { get; private set; }
    public int Skipped { get; private set; }
    readonly HashSet<Identity> links = new();
    public Entry Run(string path, CancellationToken cancel, Action<int>? progress = null)
    {
        var root = new DirectoryInfo(path);
        for (var p = root; p != null; p = p.Parent)
            if (NativeSize.Skip(p.Attributes)) throw new IOException("Choose a local folder without links or placeholders.");
        return Read(root, null, cancel, progress);
    }

    void Issue(Entry e, string message)
    {
        e.Incomplete = true;
        Skipped++;
        if (Issues.Count < 200) Issues.Add(message);
    }

    Entry Read(DirectoryInfo dir, Entry? parent, CancellationToken token, Action<int>? progress)
    {
        token.ThrowIfCancellationRequested();
        var node = new Entry(parent == null ? dir.FullName : dir.Name, true, parent);
        try
        {
            node.Modified = dir.LastWriteTimeUtc;
            if (OperatingSystem.IsWindows()) node.Id = NativeSize.Read(dir.FullName).id;
            foreach (var f in dir.EnumerateFileSystemInfos())
            {
                token.ThrowIfCancellationRequested();
                try
                {
                    if (NativeSize.Skip(f.Attributes)) { Issue(node, "Skipped link or cloud item: " + f.FullName); continue; }
                    if (f is DirectoryInfo sub)
                    {
                        node.Children!.Add(Read(sub, node, token, progress));
                        continue;
                    }
                    var info = NativeSize.Read(f.FullName);
                    bool duplicate = info.links > 1 && !links.Add(info.id);
                    node.Children!.Add(new Entry(f.Name, false, node)
                    {
                        Modified = f.LastWriteTimeUtc,
                        Bytes = duplicate ? 0 : info.bytes,
                        Logical = info.logical,
                        Id = info.id
                    });
                    if (++Files % 256 == 0) progress?.Invoke(Files);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Win32Exception)
                { Issue(node, f.FullName + " — " + ex.Message); }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Win32Exception)
        { Issue(node, dir.FullName + " — " + ex.Message); }
        node.Aggregate();
        return node;
    }
}
