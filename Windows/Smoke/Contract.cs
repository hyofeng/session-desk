using System.IO;
using System.Text;
using System.Text.Json;

namespace SessionDesk.Smoke;

// 只创建、读写本测试自己的目录，不传递真实用户的配置目录。
internal sealed class TestProfile : IDisposable
{
    public string Home { get; } = Directory.CreateTempSubdirectory("session-desk-自测 ").FullName;
    public string Wire => Path.Combine(Home, ".kimi-code", "sessions", "demo", "demo-001", "agents", "main", "wire.jsonl");
    public string Events => Path.Combine(Home, ".copilot", "session-state", "demo-002", "events.jsonl");

    public TestProfile()
    {
        foreach (var name in new[] { "PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR", "PI_PROFILE",
            "OMP_PROFILE", "PI_CONFIG_DIR", "DSH_HOME", "MINIMAX_DATA_DIR", "MAVIS_DATA_DIR",
            "WORKBUDDY_CONFIG_DIR", "WORKBUDDY_AI_CONFIG_DIR", "CODEBUDDY_CONFIG_DIR", "QODER_CONFIG_DIR",
            "QODERCN_CONFIG_DIR", "HERMES_HOME", "XDG_DATA_HOME", "OPENCODE_DB", "T3CODE_HOME" })
            Environment.SetEnvironmentVariable(name, null);
        Environment.SetEnvironmentVariable("USERPROFILE", Home);
        Environment.SetEnvironmentVariable("HOME", Home);
        Environment.SetEnvironmentVariable("LOCALAPPDATA", Path.Combine(Home, "AppData", "Local"));
        Environment.SetEnvironmentVariable("APPDATA", Path.Combine(Home, "AppData", "Roaming"));
        Environment.SetEnvironmentVariable("CODEX_HOME", Path.Combine(Home, ".codex"));
        Environment.SetEnvironmentVariable("CLAUDE_CONFIG_DIR", Path.Combine(Home, ".claude"));
        Environment.SetEnvironmentVariable("KIMI_CODE_HOME", Path.Combine(Home, ".kimi-code"));
        Environment.SetEnvironmentVariable("COPILOT_HOME", Path.Combine(Home, ".copilot"));
        Directory.CreateDirectory(Path.GetDirectoryName(Events)!);
        File.WriteAllText(Events, """
            {"type":"session.start","data":{"sessionId":"demo-002","context":{"cwd":"C:\\工作区\\项目"}}}
            {"type":"user.message","data":{"content":"校对会议记录中的决定"}}
            {"type":"assistant.message","data":{"content":"已整理本周决策。"}}
            """);
        WriteKimi("demo-001", "规划项目迭代", "请把当前迭代拆成三个验收步骤。", "先确认交互路径，再验证数据保存，最后进行端到端验收。");
        WriteKimi("demo-003", "检查离线缓存", "我们需要核对哪些离线行为？", "验证断网读取与重新连接后的同步。");
    }

    internal void WriteKimi(string id, string title, string prompt, string answer)
    {
        var dir = Path.Combine(Home, ".kimi-code", "sessions", "demo", id);
        var log = Path.Combine(dir, "agents", "main");
        Directory.CreateDirectory(log);
        File.WriteAllText(Path.Combine(dir, "state.json"), JsonSerializer.Serialize(new { title, cwd = @"C:\工作区\项目" }));
        string Message(string role, string text) => JsonSerializer.Serialize(new
            { type = "agent.message.appended", message = new { message = new { role, content = new[] { new { type = "text", text } } } } });
        File.WriteAllLines(Path.Combine(log, "wire.jsonl"), [Message("user", prompt), Message("assistant", answer)]);
    }

    public static void Check(bool condition, string reason)
    {
        if (!condition) throw new InvalidDataException(reason);
    }

    public async Task VerifyAsync(string executable)
    {
        using var host = new SessionHost(executable);
        var scan = await host.CallAsync("scan");
        Check(scan.Clients.Length == 19, "客户端数量不符");
        if (OperatingSystem.IsWindows())
            Check(scan.Sessions.Length == 3 && scan.Sessions.All(row => row.Path.StartsWith(Home)), "未进入隔离用户目录");
        var item = scan.Sessions.Single(s => s.Path == Wire);
        var keep = scan.Sessions.Single(s => s.Path == Events);
        Check(item.Title == "规划项目迭代" && item.CanDelete && !keep.CanDelete, "来源或权限错误");
        var read = await host.CallAsync("read", key: item.Key);
        Check(read.Messages.Length == 2 && read.Messages[1].Text.Contains("端到端验收"), "正文错误");
        var hit = await host.CallAsync("search", keys: [item.Key, keep.Key], query: "端到端验收");
        Check(hit.Matches.Count == 1 && hit.Matches.ContainsKey(item.Key), "全文搜索错误");
        var export = await host.CallAsync("export", key: item.Key);
        Check(export.Markdown?.Contains("端到端验收") == true && export.Markdown.Contains("规划项目迭代"), "导出结果错误");
        async Task Reject(Func<Task<Reply>> call, string reason)
        {
            try { await call(); }
            catch (InvalidOperationException) { return; }
            throw new InvalidDataException(reason);
        }
        await Reject(() => host.CallAsync("prepare", keys: [item.Key, keep.Key]), "混合只读选择未被拦截");
        await Reject(() => host.CallAsync("prepare", keys: [Wire]), "不应接受裸文件路径");
        var plan = (await host.CallAsync("prepare", keys: [item.Key])).Preview!;
        Check(plan.Ticket != null && plan.Items.Length == 1 && plan.Items.All(i => i.Files.All(f => f.StartsWith(Home))), "计划越界");
        await host.CallAsync("discard");
        await Reject(() => host.CallAsync("confirm", ticket: plan.Ticket), "已撤销的确认不应生效");
        var stale = (await host.CallAsync("prepare", keys: [item.Key])).Preview!;
        await File.AppendAllTextAsync(Wire, "{\"type\":\"metadata\"}\n");
        await Reject(() => host.CallAsync("confirm", ticket: stale.Ticket), "陈旧预览不应生效");
        Check(File.Exists(Wire) && File.Exists(Events), "陈旧预览改变了文件");
        var fresh = (await host.CallAsync("prepare", keys: [item.Key])).Preview!;
        var result = await host.CallAsync("confirm", ticket: fresh.Ticket);
        Check(result.Removed.SequenceEqual([item.Key]) && !File.Exists(Wire) && File.Exists(Events), "删除范围错误");
        await Reject(() => host.CallAsync("confirm", ticket: fresh.Ticket), "确认票据被二次使用");
        WriteKimi("demo-001", "规划项目迭代", "请把当前迭代拆成三个验收步骤。", "先确认交互路径，再验证数据保存，最后进行端到端验收。");
        Console.WriteLine("Host checks passed: 19 providers, UTF-8, search, export, scope, stale/cancelled/replayed plans.");
    }

    public void Dispose() { Directory.Delete(Home, recursive: true); }
}
