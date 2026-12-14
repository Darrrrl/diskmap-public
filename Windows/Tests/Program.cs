using Diskmap;
using System.Drawing;
using System.Text;
using System.Text.Json;

int count = 0;
void Check(bool ok, string name)
{
    if (!ok) throw new Exception("Failed: " + name);
    Console.WriteLine("PASS " + name); count++;
}

var home = Directory.CreateTempSubdirectory("diskmap-fixture-").FullName;
if (OperatingSystem.IsMacOS() && home.StartsWith("/var/")) home = "/private" + home;
try
{
    void Fixture(string relative, int length = 4096)
    {
        var path = Path.Combine(home, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, new byte[length]);
    }
    Fixture("web/package.json"); Fixture("web/node_modules/file");
    Fixture("rust/Cargo.toml"); Fixture("rust/target/debug/result");
    Fixture("dotnet/Test.CSPROJ"); Fixture("dotnet/obj/result");
    Fixture("rust/.git/config"); Fixture("sln/App.sln");
    Fixture("unity/Assets/scene"); Fixture("unity/ProjectSettings/settings"); Fixture("unity/Library/cache");
    Fixture("unreal/Game.uproject"); Fixture("unreal/Intermediate/result"); Fixture("unreal/Binaries/plugin.dll");
    Fixture("gradle/build.gradle.kts"); Fixture("gradle/build/result");
    Fixture("wrong/Library/file"); Fixture("wrong/build/file"); Fixture("wrong/Intermediate/file");
    Fixture("py/__pycache__/file.pyc");
    Fixture("AppData/Local/npm-cache/_cacache/file");
    Fixture("wrong/node_modules/file"); Fixture("wrong/target/debug/result");
    Fixture("wrong/bin/file"); Fixture("wrong/__pycache__/personal.txt");
    Fixture("AppData/Roaming/Edit/data");
    Fixture("AppData/Roaming/Edit Pro/data");
    Fixture("AppData/Local/Shared/data");
    Fixture("AppData/Local/Editor/data");
    Fixture("web/" + string.Join("/", Enumerable.Repeat("long-segment", 30)) + "/file");
    if (!OperatingSystem.IsWindows()) Directory.CreateSymbolicLink(Path.Combine(home, "loop"), home);
    var scan = new Scan();
    var root = scan.Run(home, default);
    Check(root.Bytes > 0 && root.Logical == 30 * 4096, "size totals and long paths");
    Check(root.Child("loop") == null, "links excluded");
    Check(NativeSize.Skip(FileAttributes.ReparsePoint) && NativeSize.Skip(FileAttributes.Offline) &&
        NativeSize.Skip((FileAttributes)0x400000), "junction and cloud flags");
    Check(!Review.Below(Path.Combine(home, "..", "other", "node_modules"), home) &&
          !Review.Below(Path.Combine(home, ".git", "target"), home) &&
          !Review.Below(Path.Combine(home, "node_modules"), home), "protected locations");
    var findings = Review.Find(root, home, [new("Edit", "1"), new("Edit Pro", "2"), new("Shared", "3"), new("Shared", "4")],
        DateTime.UtcNow.AddDays(100), default);
    Check(findings.Count(x => x.CanRecycle) == 8 && !findings.Any(x => x.Item.Parent?.Name == "wrong") &&
        !findings.Any(x => x.Item.Name == "Binaries"), "positive and negative developer rules");
    Check(findings.Count(x => x.Kind == "Old projects") == 7, "project detection");
    var outside = Review.Find(root, Path.Combine(home, "elsewhere"), [], DateTime.UtcNow.AddDays(100), default);
    Check(outside.Count(x => x.Kind == "Developer files") == 7 &&
        outside.Where(x => x.Kind == "Developer files").All(x => !x.CanRecycle && x.Detail.StartsWith("Review only (outside your user folder)")) &&
        outside.Single(x => x.Item.Name == "rust").Detail.StartsWith("Git status not checked (outside your user folder)"), "outside profile explained");
    Check(findings.Count(x => x.Kind == "App support") == 2 && findings.Where(x => x.Kind == "App support").All(x => !x.CanRecycle && x.Item.Name.StartsWith("Edit")), "ambiguous apps excluded");
    var tiles = Tiles.Layout(root, new RectangleF(0, 0, 800, 400)).ToList();
    Check(Math.Abs(tiles.Sum(t => t.Bounds.Width * t.Bounds.Height) - 320000) < 1, "map coverage");
    var data = Review.Export(root, home, findings, scan.Skipped);
    Check(!Encoding.UTF8.GetString(data).Contains(home) && data.Length <= 32768, "home-relative export");
    var share = new Share(data);
    var session = new Protocol(share.Token);
    string Call(string method, string uri = "diskmap://review/summary") =>
        session.Handle(JsonSerializer.Serialize(new { jsonrpc = "2.0", id = 1, method, @params = new { uri } }))!;
    const string read = "resources/read";
    Check(Call(read).Contains("error"), "handshake required");
    Call("initialize");
    session.Handle("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
    using var answer = JsonDocument.Parse(Call(read));
    Check(answer.RootElement.GetProperty("result").GetProperty("contents")[0].GetProperty("text").GetString() == Encoding.UTF8.GetString(data), "MCP matches export");
    Check(Call(read, "file:///dummy").Contains("error") && Call("tools/call").Contains("error"), "raw access and tools refused");
    share.Dispose();
    Check(Call(read).Contains("error"), "sharing revoked");
    try { new Scan().Run(home, new CancellationToken(true)); throw new Exception("Cancellation failed"); }
    catch (OperationCanceledException) { Check(true, "cancellation"); }
    var million = new Entry(home, true);
    for (int i = 0; i < 1000; i++)
    {
        var sub = new Entry(new string('長', 190) + i, true, million);
        million.Children!.Add(sub);
        for (int j = 0; j < 1000; j++) sub.Children!.Add(new Entry(j.ToString(), false, sub) { Bytes = j + 1 });
        sub.Aggregate();
    }
    million.Aggregate();
    var capped = Review.Export(million, home, [], 0);
    using var summary = JsonDocument.Parse(capped);
    Check(capped.Length <= 32768 && summary.RootElement.GetProperty("fileCount").GetInt32() == 1000000, "million-file summary cap");
    WindowsChecks.Run(Check);
    Console.WriteLine($"{count} checks passed");
}
finally { Directory.Delete(home, true); }
