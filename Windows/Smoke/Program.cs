// Runs the real app code on Windows: Recycle Bin, undo, junctions, Git, the packaged MCP helper and the window.
// Usage: Smoke <packaged app folder> <folder for screenshots> | Smoke --million <folder>
// Writes only to its own folders in the user profile and to one Recycle Bin setting, which it puts back.
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Diskmap;
using Microsoft.Win32;

static class Smoke
{
    static int passed, failed;
    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS " : "FAIL ") + name);
        if (ok) passed++; else failed++;
    }
    static void Group(string name, Action body)
    {
        try { body(); } catch (Exception e) { Check(false, $"{name}: {e}"); }
    }
    static Exception? Error(Action body) { try { body(); return null; } catch (Exception e) { return e; } }
    static string Run(string exe, params string[] args)
    {
        var start = new ProcessStartInfo(exe) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false };
        foreach (var a in args) start.ArgumentList.Add(a);
        using var p = Process.Start(start)!;
        var error = p.StandardError.ReadToEndAsync();
        var text = p.StandardOutput.ReadToEnd();
        p.WaitForExit();
        if (p.ExitCode != 0) throw new Exception($"{exe} {string.Join(' ', args)}: {error.Result}");
        return text;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct BinInfo { public int Size; public long Bytes, Items; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHQueryRecycleBinW(string? root, ref BinInfo info);
    static long BinItems()
    {
        var info = new BinInfo { Size = Marshal.SizeOf<BinInfo>() };
        Marshal.ThrowExceptionForHR(SHQueryRecycleBinW(null, ref info));
        return info.Items;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool GetVolumeNameForVolumeMountPointW(string mount, StringBuilder name, int length);

    static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    static string Sandbox() { var p = Path.Combine(Home, "diskmap-smoke-" + Guid.NewGuid().ToString("N")[..8]); Directory.CreateDirectory(p); return p; }
    static string Project(string name)
    {
        var dir = Sandbox();
        Write(Path.Combine(dir, "package.json"), 10);
        Write(Path.Combine(dir, "node_modules", "lib", name), 5000);
        Write(Path.Combine(dir, "keep", "mine.txt"), 100);
        return dir;
    }
    static void Write(string path, int length)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, Enumerable.Range(0, length).Select(i => (byte)(i % 251)).ToArray());
    }
    static Finding Find(string dir) =>
        Review.Find(new Scan().Run(dir, default), Home, [], DateTime.UtcNow, default).Single(f => f.Kind == "Developer files");

    [STAThread]
    static int Main(string[] args)
    {
        if (args is ["--million", var where]) return Million(where);
        if (args is ["--move", var folder])
        {
            var error = Error(() => Recycle.Move(Find(folder), Home));
            Console.Write(error == null ? "moved" : $"refused {error.GetType().Name} {error.HResult:X8} {error.Message}");
            return 0;
        }
        var (package, shots) = (args[0], args[1]);
        Directory.CreateDirectory(shots);
        Group("recycle and undo", RecycleAndUndo);
        Group("refusals", Refusals);
        Group("bin switched off", BinOff);
        Group("long paths", LongPaths);
        Group("links", Links);
        Group("git", GitWarnings);
        Group("helper", () => Helper(Path.Combine(package, "helper", "Mcp.exe")));
        Group("window", () => Window(shots));
        Console.WriteLine($"{passed} passed, {failed} failed");
        return failed == 0 ? 0 : 1;
    }

    static void RecycleAndUndo()
    {
        var dir = Project("a.js"); var modules = Path.Combine(dir, "node_modules");
        var before = BinItems(); var found = Find(dir);
        Check(found.CanRecycle && found.Item.Path == modules, "finds node_modules in the user folder");
        var receipt = Recycle.Move(found, Home);
        Check(!Directory.Exists(modules) && BinItems() == before + 1, "folder is in the Recycle Bin");
        Check(File.Exists(Path.Combine(dir, "keep", "mine.txt")) && File.Exists(Path.Combine(dir, "package.json")), "nothing else moved");
        Write(Path.Combine(modules, "new.txt"), 3);
        Check(Error(() => Recycle.Undo(receipt, Home)) is IOException && File.Exists(Path.Combine(modules, "new.txt")) && BinItems() == before + 1, "undo refuses to overwrite a replacement");
        Directory.Move(modules, modules + "-aside");
        Recycle.Undo(receipt, Home);
        var back = Path.Combine(modules, "lib", "a.js");
        Check(File.Exists(back) && new FileInfo(back).Length == 5000 && BinItems() == before, "undo restores the folder after the conflict is gone");
        Directory.Delete(dir, true);
    }

    static void Refusals()
    {
        var dir = Project("b.js"); var modules = Path.Combine(dir, "node_modules");
        var stale = Find(dir);
        Thread.Sleep(50); Write(Path.Combine(modules, "later.txt"), 3);
        Check(Error(() => Recycle.Move(stale, Home)) is IOException && Directory.Exists(modules), "refuses a folder that changed after the scan");
        var fresh = Find(dir);
        Check(Error(() => Recycle.Move(fresh with { CanRecycle = false }, Home)) is IOException, "refuses review-only rows");
        Check(Error(() => Recycle.Move(fresh, Path.Combine(Home, "someone-else"))) is IOException && Directory.Exists(modules), "refuses folders outside the user folder");
        using (new FileStream(Path.Combine(modules, "lib", "b.js"), FileMode.Open, FileAccess.Read, FileShare.None))
        {
            var error = Error(() => Recycle.Move(fresh, Home));
            Check(error != null && File.Exists(Path.Combine(modules, "lib", "b.js")) && File.Exists(Path.Combine(modules, "later.txt")), "a file in use stops the move and nothing is lost");
        }
        Directory.Move(modules, modules + "-real"); Directory.CreateDirectory(modules);
        Check(Error(() => Recycle.Move(fresh, Home)) is IOException && Directory.Exists(modules), "refuses a folder that was swapped");
        Directory.Delete(dir, true);
    }

    static void BinOff()
    {
        var volume = new StringBuilder(64);
        if (!GetVolumeNameForVolumeMountPointW(Path.GetPathRoot(Home)!, volume, 64)) throw new Exception("volume name");
        var id = volume.ToString(); id = id[id.IndexOf('{')..(id.IndexOf('}') + 1)];
        using var key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\" + id);
        void With(string name, int value, string label)
        {
            var old = key.GetValue(name);
            var dir = Project("c.js");
            try
            {
                key.SetValue(name, value, RegistryValueKind.DWord);
                // A new process, because the Shell reads this setting only once.
                var before = BinItems();
                var answer = Run(Environment.ProcessPath!, "--move", dir);
                var kept = File.Exists(Path.Combine(dir, "node_modules", "lib", "c.js"));
                Check(kept && answer.StartsWith("refused"), $"{label} (file kept: {kept}, new in bin: {BinItems() - before}, {answer})");
            }
            finally { if (old == null) key.DeleteValue(name, false); else key.SetValue(name, old); Directory.Delete(dir, true); }
        }
        With("NukeOnDelete", 1, "refuses when Windows is set to delete without the Recycle Bin");
        With("MaxCapacity", 0, "refuses when the folder is larger than the Recycle Bin");
    }

    static void LongPaths()
    {
        var dir = Project("d.js"); var modules = Path.Combine(dir, "node_modules");
        var deep = Path.Combine(modules, Path.Combine(Enumerable.Repeat("a-rather-long-folder-name", 14).ToArray()), "file.js");
        Write(deep, 4000);
        var found = Find(dir); var before = BinItems();
        Check(deep.Length > 260 && found.Item.Walk().Any(e => e.Name == "file.js"), "scans paths over 260 characters");
        Recycle.Receipt? receipt = null;
        var error = Error(() => receipt = Recycle.Move(found, Home));
        if (receipt != null)
        {
            Check(!Directory.Exists(modules) && BinItems() == before + 1, "recycles paths over 260 characters");
            Recycle.Undo(receipt, Home);
        }
        Check(new FileInfo(deep).Length == 4000, "long paths survive" + (error == null ? "" : " (Windows refused: " + error.Message + ")"));
        Directory.Delete(dir, true);
    }

    static void Links()
    {
        var dir = Project("e.js");
        Run("cmd.exe", "/c", "mklink", "/J", Path.Combine(dir, "loop"), dir);
        Run("cmd.exe", "/c", "mklink", "/J", Path.Combine(dir, "node_modules", "outside"), Path.Combine(dir, "keep"));
        var scan = new Scan(); var root = scan.Run(dir, default);
        Check(root.Child("loop") == null && scan.Skipped == 2 && scan.Files == 3, "junction loops are skipped");
        var found = Review.Find(root, Home, [], DateTime.UtcNow, default).Single();
        Check(!found.CanRecycle && Error(() => Recycle.Move(found, Home)) is IOException, "a folder holding a junction is review-only");
        Check(Error(() => new Scan().Run(Path.Combine(dir, "loop"), default)) is IOException, "a junction cannot be scanned directly");
        Directory.Delete(Path.Combine(dir, "loop")); Directory.Delete(Path.Combine(dir, "node_modules", "outside"));
        Directory.Delete(dir, true);
    }

    static void GitWarnings()
    {
        var dir = Sandbox(); var repo = Path.Combine(dir, "repo"); var remote = Path.Combine(dir, "remote.git");
        string git(params string[] a) => Run("git", ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", .. a]);
        Directory.CreateDirectory(repo); Run("git", "init", "-q", "--bare", remote); Run("git", "init", "-q", "-b", "main", repo);
        Write(Path.Combine(repo, "package.json"), 10); git("add", "-A"); git("commit", "-q", "-m", "one");
        string State() => Review.Find(new Scan().Run(dir, default), Home, [], DateTime.UtcNow.AddDays(100), default).Single(f => f.Item.Name == "repo").Detail;
        Check(State() == "Clean worktree · possibly unpushed commits", "warns about unpushed commits: " + State());
        git("remote", "add", "origin", remote); git("push", "-q", "origin", "main");
        Check(State() == "Clean worktree · no local-only commits found", "pushed repository is clean: " + State());
        Write(Path.Combine(repo, "new.txt"), 5);
        Check(State().StartsWith("Uncommitted changes"), "warns about uncommitted changes: " + State());
        foreach (var f in Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories)) File.SetAttributes(f, FileAttributes.Normal);
        Directory.Delete(dir, true);
    }

    static void Helper(string exe)
    {
        var data = JsonSerializer.SerializeToUtf8Bytes(new { version = 1, note = "ü長" });
        var share = new Share(data);
        var start = new ProcessStartInfo(exe, share.Token.ToString())
        { RedirectStandardInput = true, RedirectStandardOutput = true, UseShellExecute = false, StandardOutputEncoding = new UTF8Encoding(false), StandardInputEncoding = new UTF8Encoding(false) };
        using var p = Process.Start(start)!;
        JsonElement Ask(string method, string extra = "{}")
        {
            p.StandardInput.WriteLine($$"""{"jsonrpc":"2.0","id":1,"method":"{{method}}","params":{{extra}}}"""); p.StandardInput.Flush();
            return JsonDocument.Parse(p.StandardOutput.ReadLine()!).RootElement;
        }
        const string uri = """{"uri":"diskmap://review/summary"}""";
        Ask("initialize"); p.StandardInput.WriteLine("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
        var text = Ask("resources/read", uri).GetProperty("result").GetProperty("contents")[0].GetProperty("text").GetString();
        Check(text == Encoding.UTF8.GetString(data), "packaged helper returns the shared summary");
        Check(Ask("tools/call").TryGetProperty("error", out _), "packaged helper offers no tools");
        share.Dispose();
        Check(Ask("resources/read", uri).TryGetProperty("error", out _), "packaged helper is cut off after sharing stops");
        p.StandardInput.Close();
        Check(p.WaitForExit(5000), "packaged helper quits with its client");
    }

    static void Window(string shots)
    {
        var dir = Project("f.js");
        Write(Path.Combine(dir, "video.mp4"), 300_000); Write(Path.Combine(dir, "src", "main.ts"), 90_000); Write(Path.Combine(dir, "docs & notes", "ä long name.txt"), 60_000);
        Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
        using var window = new MainWindow();
        Exception? crash = null;
        Application.ThreadException += (_, e) => crash = e.Exception;
        bool Until(Func<bool> done, int seconds = 20)
        {
            var clock = Stopwatch.StartNew();
            while (!done() && crash == null && clock.Elapsed.TotalSeconds < seconds) { Application.DoEvents(); Thread.Sleep(5); }
            return crash == null && done();
        }
        void Shot(string name) { using var b = new Bitmap(window.Width, window.Height); window.DrawToBitmap(b, new Rectangle(Point.Empty, window.Size)); b.Save(Path.Combine(shots, name + ".png")); }
        window.Show(); Until(() => window.Visible); Shot("start");
        window.Start(dir);
        Check(Until(() => window.Drawn.Length == 6 && window.Results.Count == 6), $"window maps a folder ({window.Drawn.Length} tiles, {window.Results.Count} rows)");
        Shot("map");
        var src = window.Drawn.Single(t => t.Entry.Name == "src");
        window.ClickAt(Point.Round(new PointF(src.Bounds.X + src.Bounds.Width / 2, src.Bounds.Y + src.Bounds.Height / 2)));
        Check(Until(() => window.Drawn.Length == 1 && window.Results.Count == 1 && window.Results[0].Text == "main.ts"), "clicking a folder opens it");
        window.Open(src.Entry.Parent!);
        window.Search("NOTES");
        Check(Until(() => window.Results.Count == 0), "search narrows the list to files");
        window.Search(""); Until(() => window.Results.Count == 6);
        var old = window.Drawn[0].Entry;
        window.Start(Path.GetPathRoot(Home)!); Until(() => false, 1);
        var running = window.Working;
        window.Stop();
        Check(Until(() => !window.Working) && running && window.Drawn.Length == 6 && window.Drawn[0].Entry == old, "cancel stops a drive scan and keeps the old map");
        Check(crash == null, "no crash " + crash);
        window.Close(); Directory.Delete(dir, true);
    }

    static int Million(string where)
    {
        var clock = Stopwatch.StartNew();
        if (!Directory.Exists(where))
            Parallel.For(0, 1000, i =>
            {
                var sub = Directory.CreateDirectory(Path.Combine(where, (i % 20).ToString(), i.ToString())).FullName;
                for (int j = 0; j < 1000; j++) File.Create(Path.Combine(sub, j + ".txt"), 1).Dispose();
            });
        Console.WriteLine($"created in {clock.Elapsed.TotalSeconds:N0} s");
        clock.Restart();
        var scan = new Scan(); var root = scan.Run(where, default);
        Console.WriteLine($"scan: {scan.Files:N0} files in {clock.Elapsed.TotalSeconds:N1} s, {scan.Skipped} skipped, {Process.GetCurrentProcess().PeakWorkingSet64 / 1048576:N0} MiB peak");
        clock.Restart();
        var findings = Review.Find(root, Home, [], DateTime.UtcNow, default);
        Check(scan.Files == 1_000_000 && scan.Skipped == 0, "a million files on disk");
        Check(Review.Export(root, Home, findings, 0).Length <= 32768, $"review and export in {clock.Elapsed.TotalSeconds:N1} s");
        return failed;
    }
}
