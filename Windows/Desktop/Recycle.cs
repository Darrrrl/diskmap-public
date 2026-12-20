using System.Runtime.InteropServices;
namespace Diskmap;

// Only the Shell recycling API is bound. There is no permanent deletion fallback.
internal static class Recycle
{
    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem
    {
        void BindToHandler(nint context, in Guid handler, in Guid iid, out ITransferSource source);
        void GetParent(out IShellItem parent);
    }

    [ComImport, Guid("00adb003-bde9-45c6-8e29-d09f9353e108"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface ITransferSource
    {
        void Advise(); void Unadvise(); void SetProperties(); void OpenItem();
        void MoveItem(IShellItem source, IShellItem parent, [MarshalAs(UnmanagedType.LPWStr)] string name,
            uint flags, out IShellItem restored);
        void RecycleItem(IShellItem source, IShellItem bin, uint flags, out IShellItem recycled);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateItemFromParsingName(string path, nint context, in Guid iid, out IShellItem item);
    [DllImport("shell32.dll", PreserveSig = false)]
    static extern void SHGetKnownFolderItem(in Guid folder, uint flags, nint token, in Guid iid, out IShellItem item);

    static IShellItem Shell(string path)
    {
        SHCreateItemFromParsingName(path, 0, typeof(IShellItem).GUID, out var item);
        return item;
    }
    static ITransferSource Handler(IShellItem item)
    {
        item.GetParent(out var parent);
        parent.BindToHandler(0, new Guid("d5e346a1-f753-4932-b403-4574800e2498"), typeof(ITransferSource).GUID, out var source);
        return source;
    }

    internal record Receipt(Entry Original, IShellItem Recycled);
    static void Validate(Entry item, string home, bool restore)
    {
        if (item.Incomplete || !Review.Below(item.Path, home) || Review.Rule(item, home) == null ||
            new DriveInfo(Path.GetPathRoot(item.Path)!).DriveType != DriveType.Fixed)
            throw new IOException("Protected or unsupported location.");
        for (var dir = new DirectoryInfo(Path.GetDirectoryName(item.Path)!); dir != null; dir = dir.Parent)
            if (!dir.Exists || NativeSize.Skip(dir.Attributes)) throw new IOException("Missing folder or link in path.");
        if (item.Parent == null || NativeSize.Read(item.Parent.Path).id != item.Parent.Id)
            throw new IOException("Parent changed. Rescan first.");
        if (restore)
        {
            if (Path.Exists(item.Path)) throw new IOException("Restore conflict. Move the replacement aside first.");
        }
        else if (item.Id == default || NativeSize.Read(item.Path).id != item.Id ||
                Directory.GetLastWriteTimeUtc(item.Path) > item.Modified)
            throw new IOException("Folder changed. Rescan first.");
    }

    internal static Receipt Move(Finding f, string home)
    {
        if (!f.CanRecycle) throw new IOException("Review only.");
        Validate(f.Item, home, false);
        SHGetKnownFolderItem(new Guid("b7534046-3ecb-4c18-be4e-64cd4cb7d6ac"), 0, 0, typeof(IShellItem).GUID, out var bin);
        var item = Shell(f.Item.Path);
        IShellItem? recycled;
        try { Handler(item).RecycleItem(item, bin, 0x80, out recycled); }
        catch (COMException e)
        {
            throw new IOException($"Windows did not move this folder, and nothing was deleted. The Recycle Bin may be off or too small, or a file is in use. (0x{e.HResult:X8})", e);
        }
        return new(f.Item, recycled ?? throw new IOException("No receipt returned. Check the Recycle Bin."));
    }

    internal static void Undo(Receipt receipt, string home)
    {
        var entry = receipt.Original;
        Validate(entry, home, true);
        Handler(receipt.Recycled).MoveItem(receipt.Recycled, Shell(entry.Parent!.Path), entry.Name, 0, out _);
    }
}
