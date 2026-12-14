using Diskmap;
using System.Runtime.InteropServices;
using System.ComponentModel;

static class WindowsChecks
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateHardLinkW(string file, string target, nint reserved);

    public static void Run(Action<bool, string> check)
    {
        if (!OperatingSystem.IsWindows()) return;
        var folder = Directory.CreateTempSubdirectory("diskmap-ntfs-").FullName;
        try
        {
            var original = Path.Combine(folder, "original");
            var link = Path.Combine(folder, "link");
            File.WriteAllBytes(original, new byte[8192]);
            if (!CreateHardLinkW(link, original, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
            var root = new Scan().Run(folder, default);
            check(root.Logical == 16384 && root.Bytes == NativeSize.Read(original).bytes && root.Bytes > 0, "NTFS hard links counted once");
            check(root.Child("link")!.Id == root.Child("original")!.Id, "hard link identity");
            using var held = new FileStream(original, FileMode.Open, FileAccess.Read, FileShare.None);
            var locked = new Scan();
            var partial = locked.Run(folder, default);
            check(locked.Files + locked.Skipped == 2 && (partial.Incomplete || partial.Bytes == root.Bytes), "locked files accounted for");
        }
        finally { Directory.Delete(folder, true); }
    }
}
