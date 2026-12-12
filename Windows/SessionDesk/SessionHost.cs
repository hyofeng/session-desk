using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;

namespace SessionDesk;

// 子进程只接受状态键和单次确认票据。标准输入输出是两个进程之间唯一的通信通道。
internal sealed class SessionHost : IDisposable
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly Process process;
    private readonly SemaphoreSlim writer = new(1);
    private readonly ConcurrentDictionary<int, Pending> pending = new();
    private int nextId;
    private volatile bool closed;

    private sealed record Pending(TaskCompletionSource<Reply> Completion, IProgress<Reply>? Progress);

    public SessionHost(string executable)
    {
        if (!File.Exists(executable)) throw new FileNotFoundException("找不到会话引擎。请先完整解压 Session Desk。", executable);
        var utf8 = new UTF8Encoding(false);
        var start = new ProcessStartInfo(executable)
        {
            WorkingDirectory = Path.GetDirectoryName(executable)!,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = utf8,
            StandardOutputEncoding = utf8,
            StandardErrorEncoding = utf8
        };
        process = Process.Start(start) ?? throw new IOException("无法启动会话引擎。");
        process.BeginErrorReadLine();
        _ = Task.Run(ReadRepliesAsync);
    }

    public async Task<Reply> CallAsync(string action, string? key = null, string[]? keys = null,
        string? query = null, string? ticket = null, bool includeProgress = false, IProgress<Reply>? progress = null)
    {
        int id = Interlocked.Increment(ref nextId);
        var item = new Pending(new(TaskCreationOptions.RunContinuationsAsynchronously), progress);
        pending[id] = item;
        try
        {
            var json = JsonSerializer.Serialize(new { id, action, key, keys, query, ticket, includeProgress }, Json);
            await writer.WaitAsync().ConfigureAwait(false);
            try
            {
                if (closed) throw new IOException("会话引擎已退出，请重新启动应用。");
                await process.StandardInput.WriteLineAsync(json).ConfigureAwait(false);
                await process.StandardInput.FlushAsync().ConfigureAwait(false);
            }
            finally { writer.Release(); }
            var reply = await item.Completion.Task.ConfigureAwait(false);
            if (reply.Error != null) throw new InvalidOperationException(reply.Error);
            return reply;
        }
        finally { pending.TryRemove(id, out _); }
    }

    private async Task ReadRepliesAsync()
    {
        Exception failure = new EndOfStreamException("会话引擎已退出，请重新启动应用。");
        try
        {
            while (await process.StandardOutput.ReadLineAsync().ConfigureAwait(false) is string line)
            {
                var reply = JsonSerializer.Deserialize<Reply>(line, Json) ?? throw new InvalidDataException("未收到有效的引擎响应。");
                if (!pending.TryGetValue(reply.Id, out var item)) continue;
                if (reply.Progress.HasValue) item.Progress?.Report(reply);
                else item.Completion.TrySetResult(reply);
            }
        }
        catch (Exception error) { failure = error; }
        finally
        {
            closed = true;
            foreach (var item in pending.Values) item.Completion.TrySetException(failure);
        }
    }

    public void Dispose()
    {
        closed = true;
        try { process.StandardInput.Close(); }
        catch (IOException) { }
        finally { process.Dispose(); }
    }
}

internal sealed class Reply
{
    public int Id { get; set; }
    public string? Error { get; set; }
    public int? Progress { get; set; }
    public int Total { get; set; }
    public int Failures { get; set; }
    public string[] Warnings { get; set; } = [];
    public ClientInfo[] Clients { get; set; } = [];
    public Session[] Sessions { get; set; } = [];
    public ChatLine[] Messages { get; set; } = [];
    public Dictionary<string, string> Matches { get; set; } = [];
    public Preview? Preview { get; set; }
    public string? Markdown { get; set; }
    public string[] Removed { get; set; } = [];
}

internal sealed record ClientInfo(string Id, string Name, string Note, bool CanDelete, string[] Paths);
internal sealed record ChatLine(string Role, string Text, DateTimeOffset? Time);
internal sealed record Preview(string? Ticket, int Count, int Files, long Bytes, string[] Blockers,
    string[] Preserved, string[] Retained, Removal[] Items);
internal sealed record Removal(string Id, string Name, string Title, string Relation, string Project,
    string[] Files, string? Database, bool Selected);

internal sealed record Session(
    string Key, string Id, string Client, string Title, string Preview, string Project, string Path,
    string Model, string Edition, string Relation, string? Parent, string? Resume, string[] Aliases,
    int RelatedCount, long Bytes, bool Archived, bool Nested, bool CanDelete, bool Database,
    DateTimeOffset? Created, DateTimeOffset Updated)
{
    public string ProjectName => Project.Length == 0 ? "未标记项目" : System.IO.Path.GetFileName(Project.TrimEnd('\\', '/'));
    public string UpdatedText => Updated.LocalDateTime.ToString(Updated.LocalDateTime.Date == DateTime.Today ? "HH:mm" : "M月d日");
    public bool Matches(string query, string clientName) =>
        new[] { Title, Preview, Project, Id, Model, Path, Edition, clientName }.Concat(Aliases)
            .Any(field => field.Contains(query, StringComparison.OrdinalIgnoreCase));
}

internal sealed record SessionRow(Session Session, string Source, string Summary, bool Starred)
{
    public string Details => string.Join(" · ", new[] { Source, Session.Edition, Session.ProjectName }.Where(x => x.Length > 0));
    public string Flags => (Starred ? "★ " : "") + (Session.CanDelete ? "" : "只读 ");
    public string Key => Session.Key;
}

internal sealed record ReadingLine(ChatLine Line, string Source)
{
    public string Author => Line.Role switch { "user" => "我", "progress" => Source + " · 进度", _ => Source };
    public string Time => Line.Time?.LocalDateTime.ToString("MM-dd HH:mm") ?? "";
    public string Text => Line.Text;
}

internal sealed record Choice(string Id, string Name, int Count, string Glyph = "");
internal sealed record ClientRow(ClientInfo Client, int Count)
{
    public string Name => Client.Name;
    public string State => Client.CanDelete ? "支持删除预览" : "只读";
    public string Badge => Client.Name[..1].ToUpperInvariant();
}
