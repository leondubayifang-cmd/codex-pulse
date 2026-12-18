using System.Net;
using System.Net.WebSockets;
using System.Text.Json;

namespace Pulse.Core;

// This transport only deals with page ids validated by ComposerPages. It never
// accepts a destination, a script, or a command from the UI or the log reader.
internal sealed class LocalComposer : IDisposable
{
    readonly IDesktop desktop;
    readonly Endpoint host;
    readonly HttpClient discovery;
    readonly HttpMessageInvoker transport;
    readonly Dictionary<string, ClientWebSocket> sockets = new();
    readonly byte[] replyBuffer = new byte[65536];
    string? selected;
    int sequence;
    int toolbarMisses;
    bool revoked;

    public LocalComposer(IDesktop desktop, Endpoint host)
    {
        if (host.Pid <= 1 || host.Started <= 0 || host.Port is < 1024 or > 65535)
            throw new InvalidDataException();
        this.desktop = desktop;
        this.host = host;
        discovery = new HttpClient(Handler()) { MaxResponseContentBufferSize = ComposerPages.ByteLimit };
        transport = new HttpMessageInvoker(Handler());
    }

    static SocketsHttpHandler Handler() => new()
    {
        UseCookies = false, UseProxy = false, AllowAutoRedirect = false, Credentials = null,
        MaxResponseHeadersLength = 32, AutomaticDecompression = DecompressionMethods.None
    };

    void Verify()
    {
        // A transient ownership mismatch invalidates the entire registration,
        // including cleanup. Only a fresh process scan may authorize more I/O.
        if (!revoked && desktop.Owns(host)) return;
        revoked = true;
        throw new IOException("Desktop changed");
    }

    async Task<List<string>> ListAsync(CancellationToken token)
    {
        Verify();
        var url = new Uri($"http://127.0.0.1:{host.Port}/json/list");
        using var response = await discovery.GetAsync(url, token);
        if (response.StatusCode != HttpStatusCode.OK || response.RequestMessage?.RequestUri != url)
            throw new InvalidDataException();
        return ComposerPages.Parse(await response.Content.ReadAsByteArrayAsync(token), host.Port);
    }

    void Close(string page)
    {
        if (sockets.Remove(page, out var socket)) socket.Dispose();
    }

    async Task<JsonElement> EvaluateAsync(string id, string expression, CancellationToken token)
    {
        Verify();
        if (!sockets.TryGetValue(id, out var socket) || socket.State != WebSocketState.Open)
        {
            Close(id);
            sockets[id] = socket = new ClientWebSocket();
            var url = new Uri(ComposerPages.SocketUrl(host.Port, id));
            await socket.ConnectAsync(url, transport, token);
            Verify();
        }
        int requestId = ++sequence;
        var command = JsonSerializer.SerializeToUtf8Bytes(new {
            id = requestId, method = "Runtime.evaluate",
            @params = new { expression, returnByValue = true, silent = true }
        });
        await socket.SendAsync(command.AsMemory(), WebSocketMessageType.Text, true, token);
        while (true)
        {
            int count = 0;
            ValueWebSocketReceiveResult frame;
            do
            {
                if (count >= replyBuffer.Length) throw new InvalidDataException();
                frame = await socket.ReceiveAsync(replyBuffer.AsMemory(count), token);
                if (frame.MessageType != WebSocketMessageType.Text) throw new InvalidDataException();
                count += frame.Count;
            } while (!frame.EndOfMessage);
            using var json = JsonDocument.Parse(replyBuffer.AsMemory(0,count));
            var reply = json.RootElement;
            if (!reply.TryGetProperty("id", out var key) || !key.TryGetInt32(out var n) || n != requestId) continue;
            if (!reply.TryGetProperty("result", out var result) || result.TryGetProperty("exceptionDetails", out _) ||
                !result.TryGetProperty("result", out var output)) throw new InvalidDataException();
            return output.TryGetProperty("value", out var value) ? value.Clone() : default;
        }
    }

    public async Task<string?> PrepareAsync(CancellationToken token)
    {
        var pages = await ListAsync(token);
        foreach (var page in sockets.Keys.Except(pages).ToArray()) Close(page);
        // Try the last window first. A suspended renderer must leave part of
        // the probe budget for every other window, even at the 24-page cap.
        if (selected != null && pages.Remove(selected)) pages.Insert(0, selected);
        string? choice = null, title = null;
        bool failed = false;
        foreach (var page in pages)
        {
            JsonElement result;
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
            // Let the last candidate use the remaining deadline only if there
            // isn't already a usable selection to protect. Give the previously
            // selected renderer enough time even when many peers are suspended.
            if (page != pages[^1] || choice != null)
                limit.CancelAfter(Math.Clamp(850 / pages.Count, page == selected ? 200 : 1, 350));
            try { result = await EvaluateAsync(page, ComposerDisplay.Probe, limit.Token); }
            catch (Exception e) when (!revoked && Recoverable(e) && !token.IsCancellationRequested)
            {
                failed = true;
                Close(page);
                continue;
            }
            if (ComposerPages.Text(result, "title") is not string current ||
                !result.TryGetProperty("hidden", out var hidden) ||
                !result.TryGetProperty("focused", out var focus) ||
                hidden.ValueKind is not (JsonValueKind.True or JsonValueKind.False) ||
                focus.ValueKind is not (JsonValueKind.True or JsonValueKind.False) ||
                (hidden.GetBoolean() && pages.Count > 1)) continue;
            bool active = focus.GetBoolean() && !hidden.GetBoolean();
            if (choice == null || selected == page || active)
            {
                choice = page;
                title = current.Length <= 4096 ? current : "";
            }
            if (active) break;
        }
        if (choice != selected)
        {
            toolbarMisses = 0;
            using var cleanup = CancellationTokenSource.CreateLinkedTokenSource(token);
            cleanup.CancelAfter(250);
            await ClearAsync(cleanup.Token);
        }
        selected = choice;
        if (choice == null && failed) throw new IOException("No available page");
        return title;
    }

    public async Task<LinkState> PaintAsync(Reading value, CancellationToken token)
    {
        if (selected == null) return LinkState.NoPage;
        var reply = await EvaluateAsync(selected, ComposerDisplay.Paint(value), token);
        var status = reply.ValueKind == JsonValueKind.String ? reply.GetString() : null;
        const int threshold = 8;
        toolbarMisses = status == "noToolbar" ? Math.Min(threshold, toolbarMisses + 1) : 0;
        return status switch {
            "visible" => LinkState.Connected,
            "noSpace" => LinkState.NoSpace,
            "editing" => LinkState.Editing,
            "noToolbar" => toolbarMisses == threshold ? LinkState.UnrecognizedToolbar : LinkState.NoToolbar,
            _ => throw new InvalidDataException()
        };
    }

    public async Task ClearAsync(CancellationToken token)
    {
        if (selected == null || !sockets.TryGetValue(selected, out var socket) || socket.State != WebSocketState.Open)
            return;
        try { await EvaluateAsync(selected, ComposerDisplay.Remove, token); }
        catch (Exception e) when (Recoverable(e)) { Close(selected); }
    }

    internal static bool Recoverable(Exception e) =>
        e is IOException or InvalidDataException or HttpRequestException or WebSocketException or JsonException
            or OperationCanceledException or InvalidOperationException or UnauthorizedAccessException;

    public void Dispose()
    {
        foreach (var socket in sockets.Values) socket.Dispose();
        sockets.Clear();
        discovery.Dispose();
        transport.Dispose();
    }
}
