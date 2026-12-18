using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Pulse.Tests;

// A loopback fixture. It acknowledges only the three Pulse operations, never evaluates scripts.
sealed class SampleDesktop : IAsyncDisposable
{
    readonly TcpListener listener = new(IPAddress.Loopback, 0);
    readonly CancellationTokenSource stop = new();
    readonly Task work;
    public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;
    public volatile string[] Pages = [];
    public volatile string[] StalledPages = [];
    public volatile int ProbeDelay;
    public volatile string Focused = "", Result = "visible", Cleared = "", LastPaint = "", Script = "";
    public volatile bool Drop, Redirect, Stall, RedirectSocket, Hidden;
    public int Unexpected, Paints;

    public SampleDesktop()
    {
        listener.Start();
        work = Serve(stop.Token);
    }

    async Task Serve(CancellationToken token)
    {
        List<Task> handlers = [];
        try
        {
            while (!token.IsCancellationRequested)
                handlers.Add(Handle(await listener.AcceptTcpClientAsync(token), token));
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        finally { await Task.WhenAll(handlers); }
    }

    async Task Handle(TcpClient connection, CancellationToken token)
    {
        using var client = connection;
        try
        {
            using var stream = client.GetStream();
            using var reader = new StreamReader(stream, Encoding.ASCII, leaveOpen:true);
            string? request = await reader.ReadLineAsync(token);
            if (request is null) return;
            string? key = null;
            while (await reader.ReadLineAsync(token) is {Length:>0} line)
                if (line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase))
                    key = line.Split(':')[1].Trim();
            string path = request.Split(' ')[1];
            if (path == "/json/list")
            {
                string list = JsonSerializer.Serialize(Pages.Select(id => new
                {
                    id, type = "page", url = "app://-/index.html",
                    webSocketDebuggerUrl = $"ws://127.0.0.1:{Port}/devtools/page/{id}"
                }));
                string header = Redirect ? "302 Found\r\nLocation: /redirected" : "200 OK";
                await stream.WriteAsync(Encoding.ASCII.GetBytes(
                    $"HTTP/1.1 {header}\r\nConnection: close\r\nContent-Length: {list.Length}\r\n\r\n{list}"), token);
                return;
            }
            if (!path.StartsWith("/devtools/page/", StringComparison.Ordinal) || key is null)
            {
                Interlocked.Increment(ref Unexpected);
                return;
            }
            string page = path.Split('/').Last();
            if (RedirectSocket)
            {
                await stream.WriteAsync(Encoding.ASCII.GetBytes(
                    "HTTP/1.1 302 Found\r\nLocation: /moved\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"),token);
                return;
            }
            string accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(
                key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
            await stream.WriteAsync(Encoding.ASCII.GetBytes(
                $"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"),token);
            using var socket = WebSocket.CreateFromStream(stream, true, null, Timeout.InfiniteTimeSpan);
            byte[] buffer = new byte[65536];
            while (socket.State == WebSocketState.Open)
            {
                int count = 0;
                ValueWebSocketReceiveResult frame;
                do
                {
                    frame = await socket.ReceiveAsync(buffer.AsMemory(count), token);
                    if (Drop || frame.MessageType == WebSocketMessageType.Close) return;
                    count += frame.Count;
                } while (!frame.EndOfMessage);
                using var json = JsonDocument.Parse(buffer.AsMemory(0,count));
                if (Stall || StalledPages.Contains(page)) continue;
                var command = json.RootElement;
                string expression = command.GetProperty("params").GetProperty("expression").GetString()!;
                object value;
                if (expression.Contains("document.hasFocus()"))
                {
                    if (ProbeDelay > 0) await Task.Delay(ProbeDelay, token);
                    value = new { title = "Title " + page, focused = page == Focused, hidden = Hidden };
                }
                else if (expression.Contains("label.updatePulse"))
                {
                    Interlocked.Increment(ref Paints);
                    Script = expression;
                    LastPaint = page;
                    value = Result;
                }
                else if (expression.Contains("disposePulse"))
                {
                    Cleared = page;
                    value = true;
                }
                else throw new Exception("Unexpected display operation");
                var bytes = JsonSerializer.SerializeToUtf8Bytes(new {
                    id = command.GetProperty("id").GetInt32(), result = new { result = new { value } }
                });
                await socket.SendAsync(bytes.AsMemory(0, 5), WebSocketMessageType.Text, false, token);
                await socket.SendAsync(bytes.AsMemory(5), WebSocketMessageType.Text, true, token);
            }
        }
        catch (Exception e) when (e is OperationCanceledException or IOException or WebSocketException) { }
    }

    public async ValueTask DisposeAsync()
    {
        stop.Cancel();
        await work;
        listener.Stop();
        stop.Dispose();
    }
}
