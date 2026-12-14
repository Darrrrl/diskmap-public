using System.IO.Pipes;
using System.Text;
using System.Text.Json;

namespace Diskmap;

public sealed class Share : IDisposable
{
    readonly CancellationTokenSource stop = new();
    readonly Task serving;
    public readonly Guid Token = Guid.NewGuid();
    public Share(byte[] data)
    {
        if (data.Length > 32768) throw new ArgumentOutOfRangeException(nameof(data));
        serving = Serve(data.ToArray(), stop.Token);
    }
    static string Name(Guid token) => "diskmap-" + token.ToString("N");
    async Task Serve(byte[] snapshot, CancellationToken cancel)
    {
        while (!cancel.IsCancellationRequested)
        {
            using var pipe = new NamedPipeServerStream(Name(Token), PipeDirection.Out, 1, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            await pipe.WaitForConnectionAsync(cancel).ConfigureAwait(false);
            try { await pipe.WriteAsync(snapshot, cancel).ConfigureAwait(false); }
            catch (IOException) { }
        }
    }
    public void Dispose()
    {
        stop.Cancel();
        try { serving.GetAwaiter().GetResult(); } catch (OperationCanceledException) { }
        stop.Dispose();
    }
    public static string? Read(Guid token)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", Name(token), PipeDirection.In, PipeOptions.CurrentUserOnly);
            pipe.Connect(500);
            using var reader = new StreamReader(pipe, Encoding.UTF8);
            var text = reader.ReadToEnd();
            return text.Length > 0 && Encoding.UTF8.GetByteCount(text) <= 32768 ? text : null;
        }
        catch (Exception ex) when (ex is IOException or TimeoutException or UnauthorizedAccessException) { return null; }
    }
}

public sealed class Protocol(Guid token)
{
    const string Uri = "diskmap://review/summary";
    bool initialized, ready;
    public string? Handle(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            var method = root.GetProperty("method").GetString();
            if (root.GetProperty("jsonrpc").GetString() != "2.0") return null;
            if (!root.TryGetProperty("id", out var id))
            {
                if (method == "notifications/initialized" && initialized) ready = true;
                return null;
            }
            string Reply(object result) => JsonSerializer.Serialize(new { jsonrpc = "2.0", id, result });
            string Error(int code) => JsonSerializer.Serialize(new { jsonrpc = "2.0", id, error = new { code, message = "Unavailable" } });
            if (method == "initialize" && !initialized)
            {
                initialized = true;
                return Reply(new { protocolVersion = "2025-11-25", capabilities = new { resources = new { } }, serverInfo = new { name = "diskmap", version = "0.1" } });
            }
            if (method == "ping") return Reply(new { });
            if (!ready) return Error(-32601);
            if (method == "resources/templates/list") return Reply(new { resourceTemplates = Array.Empty<object>() });
            if (method == "resources/list") return Reply(new
            {
                resources = Share.Read(token) == null ? Array.Empty<object>() :
                new object[] { new { uri = Uri, name = "Storage review", mimeType = "application/json" } }
            });
            if (method != "resources/read") return Error(-32601);
            if (root.GetProperty("params").GetProperty("uri").GetString() != Uri || Share.Read(token) is not string text) return Error(-32002);
            return Reply(new { contents = new[] { new { uri = Uri, mimeType = "application/json", text } } });
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException)
        { return JsonSerializer.Serialize(new { jsonrpc = "2.0", id = (string?)null, error = new { code = -32600, message = "Invalid request" } }); }
    }
}
