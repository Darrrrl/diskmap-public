using System.Diagnostics;
using System.Text.Json;

namespace Diskmap;

public record Finding(Entry Item, string Kind, string Detail, bool CanRecycle);
public record App(string Name, string Identity);

public static class Review
{
    static bool Is(Entry e, string name) => e.Name.Equals(name, StringComparison.OrdinalIgnoreCase);
    public static bool Below(string path, string home)
    {
        var relative = Path.GetRelativePath(home, path);
        if (Path.IsPathRooted(relative)) return false;
        var parts = relative.Split(Path.DirectorySeparatorChar);
        return parts.Length >= 2 && !parts.Any(p => p is "." or ".." || p.Contains(':') ||
            p.Equals(".git", StringComparison.OrdinalIgnoreCase) || p.StartsWith('$') || p.EndsWith(' ') || p.EndsWith('.'));
    }

    // Why a finding is review-only, shown next to greyed-out rows.
    static string Why(Entry e, string home) =>
        e.Incomplete ? "scan incomplete" :
        !e.Path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ? "outside your user folder" : "protected location";
    static bool Has(Entry dir, params string[] extensions) =>
        dir.Children!.Any(f => !f.Directory && extensions.Contains(Path.GetExtension(f.Name), StringComparer.OrdinalIgnoreCase));
    static bool Unity(Entry dir) => dir.Child("Assets") is { Directory: true } && dir.Child("ProjectSettings") is { Directory: true };
    static bool Gradle(Entry dir) => dir.Children!.Any(f => !f.Directory &&
        (f.Name.StartsWith("build.gradle", StringComparison.OrdinalIgnoreCase) || f.Name.StartsWith("settings.gradle", StringComparison.OrdinalIgnoreCase)));
    static readonly string[] DotNet = [".csproj", ".vbproj", ".fsproj"];
    static readonly string[] Markers = [".git", "Cargo.toml", "package.json", "go.mod", "pyproject.toml", "Package.swift"];
    static bool Project(Entry dir) => dir.Children!.Any(c => Markers.Contains(c.Name, StringComparer.OrdinalIgnoreCase)) ||
        Has(dir, [.. DotNet, ".sln", ".uproject"]) || Unity(dir) || Gradle(dir);

    public static string? Rule(Entry e, string home)
    {
        if (!e.Directory || e.Parent is not Entry p) return null;
        if ((Is(e, "Library") || Is(e, "Temp") || Is(e, "Obj") || Is(e, "Logs")) && Unity(p))
            return "Unity cache and build output. Unity regenerates it when the project opens, which can take a while.";
        if ((Is(e, "Intermediate") || Is(e, "DerivedDataCache") || (Is(e, "Binaries") && p.Child("Source") is { Directory: true })) && Has(p, ".uproject"))
            return "Unreal build output and caches. Unreal rebuilds them when the project opens.";
        if ((Is(e, "build") || Is(e, ".gradle")) && Gradle(p))
            return "Gradle build output. Gradle rebuilds it, and its clean task removes the same folder.";
        if (Is(e, "node_modules") && p.Child("package.json") is { Directory: false })
            return "JavaScript dependencies. Reinstall with your project's package manager.";
        if (Is(e, "target") && p.Child("Cargo.toml") is { Directory: false } &&
            (e.Child("CACHEDIR.TAG") != null || e.Child("debug") != null || e.Child("release") != null))
            return "Rust build output. Cargo rebuilds it.";
        if ((Is(e, "bin") || Is(e, "obj")) && Has(p, DotNet))
            return ".NET build output. Rebuild the project to regenerate it.";
        if (Is(e, "__pycache__") && e.Children!.All(c => !c.Directory && c.Name.EndsWith(".pyc")))
            return "Python bytecode. Python regenerates it when importing modules.";
        if (Is(e, "_cacache") && e.Path.Equals(Path.Combine(home, "AppData", "Local", "npm-cache", "_cacache"), StringComparison.OrdinalIgnoreCase))
            return "npm download cache. Packages may need to download again.";
        return null;
    }

    public static List<Finding> Find(Entry root, string home, IEnumerable<App> installed, DateTime now, CancellationToken token)
    {
        var found = new List<Finding>();
        var apps = installed.GroupBy(a => a.Name, StringComparer.OrdinalIgnoreCase)
            .Where(g => g.Select(x => x.Identity).Distinct().Count() == 1)
            .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
        var stack = new Stack<(Entry node, bool nested)>();
        stack.Push((root, false));
        while (stack.TryPop(out var next))
        {
            token.ThrowIfCancellationRequested();
            var (e, nested) = next;
            if (!e.Directory || Is(e, ".git") || e.Name.StartsWith('$')) continue;
            var rule = Rule(e, home);
            if (rule != null)
            {
                var ok = !e.Incomplete && Below(e.Path, home);
                if (e.Bytes > 0) found.Add(new(e, "Developer files", ok ? rule : $"Review only ({Why(e, home)}). {rule}", ok));
                continue;
            }
            if (apps.TryGetValue(e.Name, out var app) && e.Parent is Entry parent &&
                new[] { "Local", "Roaming" }.Any(n => parent.Path.Equals(Path.Combine(home, "AppData", n), StringComparison.OrdinalIgnoreCase)))
                found.Add(new(e, "App support", "Uncertain · exact display name only · " + app.Identity, false));
            if (!nested && Project(e))
            {
                nested = true;
                if (e.Modified <= now.AddDays(-90))
                    found.Add(new(e, "Old projects", GitState(e, home), false));
            }
            foreach (var child in e.Children!) if (child.Directory) stack.Push((child, nested));
        }
        return found.OrderByDescending(x => x.Item.Bytes).ToList();
    }

    static string GitState(Entry e, string home)
    {
        if (e.Child(".git") == null) return "No Git repository at project root";
        if (e.Incomplete || !Below(e.Path, home)) return $"Git status not checked ({Why(e, home)}) — check manually";
        const string unknown = "Git status unavailable — check manually";
        if (!OperatingSystem.IsWindows() || e.Child(".git") is not { Directory: true } git || git.Child("config") == null ||
            git.Child("commondir") != null || git.Child("config.worktree") != null) return unknown;
        string Run(params string[] args)
        {
            var start = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd", "git.exe"))
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            foreach (var key in start.Environment.Keys.Where(k => k.StartsWith("GIT_", StringComparison.OrdinalIgnoreCase)).ToArray())
                start.Environment.Remove(key);
            start.Environment["GIT_CONFIG_GLOBAL"] = "NUL";
            start.Environment["GIT_CONFIG_NOSYSTEM"] = "1";
            start.Environment["GIT_NO_LAZY_FETCH"] = "1";
            start.Environment["GIT_TERMINAL_PROMPT"] = "0";
            start.Environment["GIT_ALLOW_PROTOCOL"] = "";
            foreach (var a in new[] { "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=NUL", "-C", e.Path }.Concat(args))
                start.ArgumentList.Add(a);
            using var proc = Process.Start(start)!;
            var stdout = proc.StandardOutput.ReadToEndAsync();
            proc.BeginErrorReadLine();
            if (!proc.WaitForExit(10000)) { proc.Kill(true); throw new IOException(); }
            if (proc.ExitCode != 0) throw new IOException();
            return stdout.GetAwaiter().GetResult();
        }
        try
        {
            var keys = Run("config", "--file", ".git/config", "--no-includes", "--name-only", "--list");
            if (new[] { "include", "filter.", "core.worktree", "extensions.", "alternaterefscommand" }.Any(x => keys.Contains(x, StringComparison.OrdinalIgnoreCase)))
                return unknown;
            var dirty = Run("status", "--porcelain", "--ignore-submodules=all").Length > 0;
            var local = Run("rev-list", "--max-count=1", "HEAD", "--branches", "--not", "--remotes").Length > 0;
            return (dirty ? "Uncommitted changes" : "Clean worktree") + (local ? " · possibly unpushed commits" : " · no local-only commits found");
        }
        catch (Exception ex) when (ex is IOException or System.ComponentModel.Win32Exception or InvalidOperationException) { return unknown; }
    }

    public static byte[] Export(Entry root, string home, List<Finding> findings, int skipped, long? capacity = null, long? available = null)
    {
        string Display(Entry e)
        {
            var rel = Path.GetRelativePath(home, e.Path);
            if (rel == ".") return "~";
            return Path.IsPathRooted(rel) || rel.StartsWith("..") ? e.Path : "~/" + rel.Replace('\\', '/');
        }
        object Row(Entry e) => new { path = Display(e), bytes = e.Bytes };
        var files = new PriorityQueue<Entry, long>();
        var folders = new PriorityQueue<Entry, long>();
        int fileCount = 0;
        foreach (var e in root.Walk())
        {
            if (!e.Directory) fileCount++;
            if (e == root || e.Bytes <= 0) continue;
            var q = e.Directory ? folders : files;
            if (q.Count < 20) q.Enqueue(e, e.Bytes);
            else if (q.Peek().Bytes < e.Bytes) q.DequeueEnqueue(e, e.Bytes);
        }
        IEnumerable<object> Top(PriorityQueue<Entry, long> q, int n) =>
            q.UnorderedItems.OrderByDescending(x => x.Priority).Take(n).Select(x => Row(x.Element));
        foreach (var n in new[] { 20, 10, 5, 2, 1, 0 })
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new
            {
                version = 1,
                root = Display(root),
                scanBytes = root.Bytes,
                fileCount,
                scanErrors = skipped,
                volumeBytes = capacity,
                availableBytes = available,
                largestFiles = Top(files, n),
                largestFolders = Top(folders, n),
                groups = findings.GroupBy(f => f.Kind).Select(g => new
                {
                    category = g.Key,
                    count = g.Count(),
                    items = g.Take(n).Select(f => new { path = Display(f.Item), bytes = f.Item.Bytes, detail = f.Detail, lastModifiedUtc = f.Item.Modified })
                })
            });
            if (bytes.Length <= 32768) return bytes;
        }
        throw new IOException("Root path exceeds the summary limit.");
    }
}
