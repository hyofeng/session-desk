using System.ComponentModel;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media.Imaging;

namespace SessionDesk;

public partial class MainWindow : Window
{
    private readonly string preferences = Path.Combine(
        Environment.GetEnvironmentVariable("LOCALAPPDATA") ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "SessionDesk", "favorites.json");
    private readonly HashSet<string> stars = new(StringComparer.Ordinal);
    private SessionHost? host;
    private Dictionary<string, ClientInfo> clients = [];
    private Session[] library = [];
    private string[] warnings = [];
    private string section = "all";
    private string? source;
    private string? project;
    private SessionRow[] rows = [];
    private Session? current;
    private ChatLine[] transcript = [];
    private ReadingLine[] reading = [];
    private int[] hits = [];
    private int cursor;
    private int searchVersion, readVersion;
    private bool rebinding, closed, busy, searching, confirming;
    private SessionHost Engine => host ?? throw new InvalidOperationException("未连接本地会话引擎");
    private bool FullText => SearchBody.IsChecked == true;
    private string Query => FindBox.Text.Trim();
    private static readonly Regex Uuid = new(@"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", RegexOptions.CultureInvariant);

    public MainWindow()
    {
        InitializeComponent();
        AppMark.Source = Icon is BitmapFrame { Decoder: { } decoder }
            ? decoder.Frames.MaxBy(frame => frame.PixelWidth) : Icon;
        SessionList.ContextMenu = new ContextMenu();
        SessionList.ContextMenuOpening += OpenContext;
    }

    private async void OnLoaded(object sender, RoutedEventArgs e)
    {
        if (host != null) return;
        try
        {
            if (File.Exists(preferences))
            {
                var saved = JsonSerializer.Deserialize<string[]>(await File.ReadAllBytesAsync(preferences));
                if (saved != null) stars.UnionWith(saved);
            }
        }
        catch (Exception error) { ShowError("无法读取收藏", error); }
        try
        {
            host = new SessionHost(Path.Combine(AppContext.BaseDirectory, "engine", "SessionDeskHost.exe"));
            await RefreshAsync();
        }
        catch (Exception error)
        {
            ReaderNotice.Text = "启动失败\n" + error.Message;
            Status.Text = error.Message;
            Refresh.IsEnabled = false;
            UpdateActions();
        }
    }

    private void OnClosing(object? sender, CancelEventArgs e)
    {
        if (!confirming) return;
        e.Cancel = true;
        Status.Text = "正在执行删除和重检，请等待操作结束。";
    }

    private void OnClosed(object? sender, EventArgs e)
    {
        closed = true;
        ++searchVersion;
        ++readVersion;
        host?.Dispose();
    }

    private async void Run(Func<Task> action)
    {
        try { await action(); }
        catch (Exception error) { if (!closed) ShowError("操作未完成", error); }
    }

    private void ShowError(string title, Exception error)
    {
        MessageBox.Show(this, error.Message, title, MessageBoxButton.OK, MessageBoxImage.Warning);
    }

    private async Task RefreshAsync()
    {
        if (busy || closed) return;
        busy = true;
        ++searchVersion;
        ++readVersion;
        Status.Text = "正在读取本机对话…";
        UpdateActions();
        try
        {
            var scan = await Engine.CallAsync("scan");
            if (closed) return;
            library = scan.Sessions;
            clients = scan.Clients.ToDictionary(c => c.Id);
            warnings = scan.Warnings;
            Warnings.Visibility = Show(warnings.Length != 0);
            Warnings.Content = $"{warnings.Length} 项读取提示";
            AllSources.Content = $"全部来源（{clients.Count}）";
            if (!ScopeRows().Any(s => s.Project == project)) project = null;
            RefreshNavigation();
            Status.Text = $"本机 · {DateTime.Now:HH:mm} 更新    {library.Select(s => s.Client).Distinct().Count()} 个来源有记录";
        }
        finally
        {
            busy = false;
            UpdateActions();
        }
        await FilterAsync();
    }

    private bool InSection(Session item, string id) => id switch
    {
        "favorites" => stars.Contains(item.Key),
        "archived" => item.Archived && !item.Nested,
        "related" => item.Nested,
        _ => !item.Archived && !item.Nested
    };

    private Session[] ScopeRows() => library.Where(s => InSection(s, section) && (source == null || s.Client == source)).ToArray();

    private static void BindChoices(ListBox list, Choice[] choices, string? selected)
    {
        list.ItemsSource = choices;
        list.SelectedItem = choices.FirstOrDefault(c => c.Id == selected);
    }

    private void RefreshNavigation()
    {
        rebinding = true;
        try
        {
            Choice Category(string id, string title, string glyph) => new(id, title, library.Count(s => InSection(s, id)), glyph);
            BindChoices(Sections, [
                Category("all", "全部对话", "\uE8BD"), Category("favorites", "我的收藏", "\uE734"),
                Category("archived", "已归档", "\uE7B8"), Category("related", "关联对话", "\uE8CE")
            ], section);
            var counts = library.Where(s => InSection(s, section)).CountBy(s => s.Client).ToDictionary();
            var detected = library.Select(s => s.Client).ToHashSet();
            BindChoices(Sources, clients.Values.Where(c => detected.Contains(c.Id) || source == c.Id)
                .Select(c => new Choice(c.Id, c.Name, counts.GetValueOrDefault(c.Id), "\uE756")).ToArray(), source);
            ResetSource.Visibility = Show(source != null);
            ResetProject.Visibility = Show(project != null);
            RefreshProjects();
        }
        finally { rebinding = false; }
    }

    private void RefreshProjects()
    {
        var grouped = ScopeRows().GroupBy(s => s.Project).ToList();
        var similar = grouped.CountBy(group => group.First().ProjectName).ToDictionary();
        var items = grouped.Where(g => g.Key.Contains(ProjectQuery.Text.Trim(), StringComparison.OrdinalIgnoreCase))
            .Select(g => new Choice(g.Key, similar[g.First().ProjectName] > 1 ? g.Key : g.First().ProjectName, g.Count(), "\uE8B7"))
            .OrderByDescending(c => c.Count).ThenBy(c => c.Name).ToArray();
        BindChoices(Projects, items, project);
    }

    private void FilterProjects(object sender, TextChangedEventArgs e)
    {
        if (!IsLoaded || rebinding) return;
        rebinding = true;
        try
        {
            ProjectHint.Visibility = Show(ProjectQuery.Text.Length == 0);
            RefreshProjects();
        }
        finally { rebinding = false; }
    }

    private void SelectScope(string category, string? provider = null, string? folder = null)
    {
        section = category;
        source = provider;
        project = folder;
        if (ExactId() != null)
        {
            rebinding = true;
            FindBox.Clear();
            rebinding = false;
        }
        RefreshNavigation();
        Run(FilterAsync);
    }

    private void ChangeSection(object sender, SelectionChangedEventArgs e)
    {
        if (!rebinding && Sections.SelectedItem is Choice c) SelectScope(c.Id);
    }

    private void ChangeSource(object sender, SelectionChangedEventArgs e)
    {
        if (!rebinding && Sources.SelectedItem is Choice c) SelectScope(section, c.Id);
    }

    private void ChangeProject(object sender, SelectionChangedEventArgs e)
    {
        if (!rebinding && Projects.SelectedItem is Choice c) SelectScope(section, source, c.Id);
    }

    private void ClearSource(object sender, RoutedEventArgs e) => SelectScope(section);
    private void ClearProject(object sender, RoutedEventArgs e) => SelectScope(section, source);
    private void ClearSearch(object sender, RoutedEventArgs e) { FindBox.Clear(); FindBox.Focus(); }
    private void Reload(object sender, RoutedEventArgs e) => Run(RefreshAsync);

    private void OnQueryChanged(object sender, TextChangedEventArgs e)
    {
        if (IsLoaded && !rebinding && host != null && !busy) Run(FilterAsync);
    }

    private void OnSearchMode(object sender, RoutedEventArgs e)
    {
        FindBox.Focus();
        Run(FilterAsync);
    }

    private void OnSort(object sender, SelectionChangedEventArgs e)
    {
        if (IsLoaded && !rebinding && host != null) Run(FilterAsync);
    }

    private string? ExactId()
    {
        if (FullText || Query.Length == 0) return null;
        if (library.Any(s => s.Id == Query || s.Aliases.Contains(Query))) return Query;
        var uuid = Uuid.Match(Query);
        return uuid.Success ? uuid.Value.ToLowerInvariant() : null;
    }

    private async Task FilterAsync()
    {
        var version = ++searchVersion;
        var query = Query;
        var exact = ExactId();
        FindHint.Text = FullText ? "搜索提问和回答     Ctrl+F" : "查找标题、项目、会话 ID 或模型     Ctrl+F";
        FindHint.Visibility = Show(FindBox.Text.Length == 0);
        ClearQuery.Visibility = Show(FindBox.Text.Length > 0);
        ListTitle.Text = exact != null ? "按 ID 查找" : (Projects.SelectedItem as Choice)?.Name ??
            (Sources.SelectedItem as Choice)?.Name ?? (Sections.SelectedItem as Choice)?.Name ?? "全部对话";
        var candidates = exact != null
            ? library.Where(s => s.Id.Equals(exact, StringComparison.OrdinalIgnoreCase) || s.Aliases.Contains(exact)).ToArray()
            : ScopeRows().Where(s => project == null || s.Project == project).ToArray();
        var cancel = searching;
        searching = false;
        SearchProgress.Visibility = Visibility.Collapsed;
        if (cancel) _ = CancelSearchAsync();
        if (!FullText || query.Length == 0 || candidates.Length == 0)
        {
            if (exact == null && query.Length != 0) candidates = candidates.Where(s => s.Matches(query, clients[s.Client].Name)).ToArray();
            ApplyRows(candidates, null);
            return;
        }
        searching = true;
        SearchProgress.Maximum = candidates.Length;
        SearchProgress.Value = 0;
        SearchProgress.Visibility = Visibility.Visible;
        ApplyRows([], null);
        await Task.Delay(225);
        if (version != searchVersion || closed) return;

        void Update(Reply result)
        {
            if (version != searchVersion || closed || !searching) return;
            SearchProgress.Value = result.Progress ?? candidates.Length;
            ApplyRows(candidates.Where(s => result.Matches.ContainsKey(s.Key)), result.Matches, partial: true);
        }
        try
        {
            var reply = await Engine.CallAsync("search", keys: candidates.Select(s => s.Key).ToArray(), query: query,
                progress: new Progress<Reply>(Update));
            if (version != searchVersion || closed) return;
            Update(reply);
            Status.Text = $"已搜索 {candidates.Length} 条对话 · 命中 {reply.Matches.Count} 条"
                + (reply.Failures > 0 ? $" · {reply.Failures} 条正文不完整" : "");
        }
        catch (Exception) when (version != searchVersion || closed) { }
        finally
        {
            if (version == searchVersion)
            {
                searching = false;
                SearchProgress.Visibility = Visibility.Collapsed;
                if (rows.Length == 0) ListEmpty.Text = "没有匹配的对话";
            }
        }
    }

    private async Task CancelSearchAsync()
    {
        try { await Engine.CallAsync("cancelSearch"); }
        catch (Exception) when (closed) { }
    }

    private void ApplyRows(IEnumerable<Session> found, Dictionary<string, string>? snippets, bool partial = false)
    {
        var ordered = Sort.SelectedIndex switch
        {
            1 => found.OrderBy(s => s.Updated),
            2 => found.OrderByDescending(s => s.Bytes),
            3 => found.OrderBy(s => s.Title),
            _ => found.OrderByDescending(s => s.Updated)
        };
        rows = ordered.Select(s => new SessionRow(s, clients[s.Client].Name,
            snippets?.GetValueOrDefault(s.Key) ?? (s.Preview.Length > 0 ? s.Preview : s.Relation), stars.Contains(s.Key))).ToArray();
        var previous = current?.Key;
        // 搜索分批返回时，保留用户已选中的会话，避免刷新把多选变成第一条。
        var batch = partial && SessionList.SelectedItems.Count > 1
            ? Selected.Select(s => s.Key).ToHashSet() : null;
        rebinding = true;
        try
        {
            SessionList.ItemsSource = rows;
            if (batch != null)
            {
                foreach (var row in rows.Where(r => batch.Contains(r.Key))) SessionList.SelectedItems.Add(row);
            }
            else SessionList.SelectedItem = rows.FirstOrDefault(s => s.Key == previous) ?? rows.FirstOrDefault();
        }
        finally { rebinding = false; }
        Count.Text = rows.Length.ToString();
        ListEmpty.Text = rows.Length > 0 ? "" : searching ? "正在查找正文…" :
            Query.Length > 0 ? "没有匹配的对话" : "没有对话\n可在「全部来源」查看存储位置";
        if (!partial || batch != null || (SessionList.SelectedItem as SessionRow)?.Key != previous) SelectRows();
    }

    private Session[] Selected => SessionList.SelectedItems.Cast<SessionRow>().Select(row => row.Session).ToArray();

    private void OnSelection(object sender, SelectionChangedEventArgs e)
    {
        if (!rebinding) SelectRows();
    }

    private void SelectRows()
    {
        var selection = Selected;
        current = selection.Length == 1 ? selection[0] : null;
        BatchBar.Visibility = Show(selection.Length > 1);
        BatchCount.Text = $"已选 {selection.Length} 条";
        transcript = [];
        reading = [];
        hits = [];
        UpdateActions();
        Messages.ItemsSource = null;
        var version = ++readVersion;
        Reader.Visibility = Show(current != null);
        ReaderNotice.Visibility = Show(current == null);
        if (current == null)
        {
            ReaderNotice.Text = selection.Length > 1
                ? $"已选中 {selection.Length} 条对话\n" + (selection.Any(s => !s.CanDelete)
                    ? "其中包含只读会话，请在原客户端管理。" : "按 Ctrl+Delete 核对删除范围，确认后才会执行。")
                : "选择一条对话\n按住 Ctrl 或 Shift 可多选";
            return;
        }
        var item = current;
        Origin.Text = string.Join("  ·  ", new[] { clients[item.Client].Name, item.Edition, item.Model,
            item.CanDelete ? "" : "只读", item.Archived ? "已归档" : "" }.Where(s => s.Length > 0));
        Origin.ToolTip = item.CanDelete ? item.Relation : "只读，请在原客户端删除";
        ConversationTitle.Text = item.Title;
        ConversationTitle.ToolTip = item.Title;
        CopyId.Content = $"{item.Id[..Math.Min(8, item.Id.Length)]}   复制 ID";
        ProjectName.Text = item.Project.Length == 0 ? "未标记项目" : item.Project;
        ProjectName.ToolTip = item.Project;
        ReaderEmpty.Text = "正在读取…";
        ReadWarning.Visibility = MatchBar.Visibility = ShowProgress.Visibility = Visibility.Collapsed;
        LineCount.Text = "";
        Run(async () =>
        {
            try
            {
                var reply = await Engine.CallAsync("read", key: item.Key);
                if (version != readVersion || closed) return;
                transcript = reply.Messages;
                ReadWarning.Text = string.Join("\n", reply.Warnings);
                ReadWarning.Visibility = Show(reply.Warnings.Length > 0);
                ShowTranscript();
            }
            catch (Exception error)
            {
                if (!closed && version == readVersion) ReaderEmpty.Text = "读取失败 · " + error.Message;
            }
        });
    }

    private void UpdateActions()
    {
        var selection = Selected;
        Star.IsEnabled = Info.IsEnabled = current != null && !busy;
        bool starred = current != null && stars.Contains(current.Key);
        Star.Content = starred ? "\uE735" : "\uE734";
        Star.ToolTip = starred ? "取消收藏" : "收藏";
        Export.IsEnabled = current != null && !busy && transcript.Length > 0;
        Remove.IsEnabled = selection.Length > 0 && selection.All(row => row.CanDelete) && !busy;
        Remove.ToolTip = selection.Any(row => !row.CanDelete) ? "含只读对话，请在原客户端删除" : "预览删除范围 (Ctrl+Delete)";
        Refresh.IsEnabled = AllSources.IsEnabled = host != null && !busy;
    }

    private static Visibility Show(bool value) => value ? Visibility.Visible : Visibility.Collapsed;
}
