using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace SessionDesk;

internal sealed class DetailDialog : Window
{
    private readonly StackPanel body = new();
    private readonly WrapPanel actions = new() { HorizontalAlignment = HorizontalAlignment.Right };

    public DetailDialog(Window owner, string caption, string heading)
    {
        Owner = owner;
        Title = caption;
        Width = 680;
        Height = 540;
        MinWidth = 520;
        MinHeight = 340;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var panel = new DockPanel { Margin = new Thickness(22) };
        var title = new TextBlock { Text = heading, FontSize = 21, FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap, MaxHeight = 70, Margin = new Thickness(0, 0, 0, 14) };
        DockPanel.SetDock(title, Dock.Top);
        panel.Children.Add(title);
        DockPanel.SetDock(actions, Dock.Bottom);
        panel.Children.Add(actions);
        panel.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        Content = panel;
    }

    public void AddText(string label, string value)
    {
        body.Children.Add(new TextBlock { Text = label, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 9, 0, 5) });
        body.Children.Add(new TextBox { Text = value, TextWrapping = TextWrapping.Wrap, IsReadOnly = true,
            Background = Brushes.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(1, 3, 10, 5) });
    }

    public void AddLink(string text, Action click)
    {
        var link = new Button { Content = new TextBlock { Text = text, TextTrimming = TextTrimming.CharacterEllipsis },
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 4, 12, 4) };
        link.Click += (_, _) => { Close(); click(); };
        body.Children.Add(link);
    }

    public void AddAction(string label, Action action)
    {
        var button = MakeButton(label);
        button.Click += (_, _) => action();
    }

    public void AddCancel(string label = "关闭")
    {
        var button = MakeButton(label);
        button.IsCancel = true;
        Loaded += (_, _) => button.Focus();
    }

    public void AddDelete()
    {
        var button = MakeButton("永久删除");
        button.Background = new SolidColorBrush(Color.FromRgb(184, 37, 41));
        button.Foreground = Brushes.White;
        button.Click += (_, _) => DialogResult = true;
    }

    private Button MakeButton(string label)
    {
        var button = new Button { Content = label, Padding = new Thickness(15, 6, 15, 6), MinWidth = 85,
            Margin = new Thickness(8, 16, 0, 0) };
        actions.Children.Add(button);
        return button;
    }
}

public partial class MainWindow
{
    private void ShowDirectory(object sender, RoutedEventArgs e)
    {
        if (clients.Count == 0 || busy) return;
        var counts = library.CountBy(row => row.Client).ToDictionary();
        var dialog = new ClientWindow(clients.Values.Select(c => new ClientRow(c, counts.GetValueOrDefault(c.Id))).ToArray(), source)
            { Owner = this };
        if (dialog.ShowDialog() != true) return;
        rebinding = true;
        FindBox.Clear();
        rebinding = false;
        SelectScope("all", dialog.SelectedId);
    }

    private void ShowInfo(object sender, RoutedEventArgs e)
    {
        if (current is not Session row || busy) return;
        var dialog = new DetailDialog(this, "对话信息", row.Title);
        var origin = string.Join(" · ", new[] { clients[row.Client].Name, row.Edition, row.Relation }.Where(v => v.Length > 0));
        dialog.AddText(origin, $"ID  {row.Id}\n创建  {row.Created?.LocalDateTime.ToString("g") ?? "未知"}\n更新  {row.Updated.LocalDateTime:g}\n项目  {row.Project}");
        dialog.AddText(row.Database ? "共享数据库" : $"对话文件 · {row.Bytes:N0} 字节", row.Path);
        if (row.Aliases.Length > 0) dialog.AddText("回退版本", string.Join("\n", row.Aliases));
        if (!row.CanDelete) dialog.AddText("管理权限", "只读。请在原客户端管理此会话。");
        if (row.Resume != null)
        {
            dialog.AddText("恢复命令 · PowerShell", row.Resume);
            dialog.AddAction("复制恢复命令", () => Copy(row.Resume, "已复制恢复命令"));
        }
        foreach (var related in library.Where(s => s.Key == row.Parent || s.Parent == row.Key))
        {
            dialog.AddLink((related.Key == row.Parent ? "上级" : related.Relation) + " · " + related.Title, () =>
            {
                rebinding = true;
                SearchBody.IsChecked = false;
                FindBox.Text = related.Id;
                rebinding = false;
                Run(async () =>
                {
                    await FilterAsync();
                    SessionList.SelectedItem = rows.FirstOrDefault(s => s.Key == related.Key);
                });
            });
        }
        dialog.AddAction("复制 ID", () => Copy(row.Id, "已复制会话 ID"));
        dialog.AddAction("在资源管理器中显示", () => RevealFile(row));
        dialog.AddCancel();
        dialog.ShowDialog();
    }

    private void ShowWarnings(object sender, RoutedEventArgs e)
    {
        var dialog = new DetailDialog(this, "读取提示", $"{warnings.Length} 项资料未能完整读取");
        dialog.AddText("请检查路径或客户端版本后刷新", string.Join("\n\n", warnings));
        dialog.AddCancel();
        dialog.ShowDialog();
    }

    private static string DescribeRemoval(Removal row)
    {
        var lines = new List<string> { row.Id };
        if (row.Project.Length > 0) lines.Add(row.Project);
        if (row.Database != null) lines.Add("仅清理指定 ID 的记录 · " + row.Database);
        lines.AddRange(row.Files);
        return string.Join("\n", lines);
    }

    private bool ConfirmDeletion(Preview preview)
    {
        bool enabled = preview.Ticket != null && preview.Blockers.Length == 0;
        var dialog = new DetailDialog(this, "核对删除范围", enabled ? "永久删除这些本地对话？" : "当前无法安全删除");
        if (!enabled) dialog.AddText("阻止原因", string.Join("\n", preview.Blockers));
        dialog.AddText($"已选 {preview.Count} 条，另有 {preview.Items.Length - preview.Count} 条关联记录",
            $"独立文件 {preview.Files} 个，{preview.Bytes:N0} 字节。数据库会话 {preview.Items.Count(item => item.Database != null)} 条。\n" +
            "清理包含下面列出的目标和匹配的客户端索引。不会进入回收站，无法撤销。跨来源操作不能整体回滚。");
        if (preview.Preserved.Length > 0) dialog.AddText("保留的独立分叉", string.Join("\n", preview.Preserved));
        if (preview.Retained.Length > 0) dialog.AddText("保留的旧版文件，清理后将重新可见", string.Join("\n", preview.Retained));
        foreach (var row in preview.Items.OrderByDescending(i => i.Selected))
            dialog.AddText($"{row.Name} · {(row.Selected ? "已选" : row.Relation)} · {row.Title}", DescribeRemoval(row));
        dialog.AddCancel("取消");
        if (enabled) dialog.AddDelete();
        return dialog.ShowDialog() == true;
    }

    private void ReviewSelected(object sender, RoutedEventArgs e)
    {
        if (busy || !Remove.IsEnabled) return;
        var keys = Selected.Select(s => s.Key).ToArray();
        Run(async () =>
        {
            bool refreshNeeded = false;
            string? message = null;
            busy = true;
            UpdateActions();
            Status.Text = "正在核对删除范围…";
            try
            {
                var response = await Engine.CallAsync("prepare", keys: keys);
                if (closed) return;
                var preview = response.Preview ?? throw new InvalidDataException("缺少删除计划");
                if (!ConfirmDeletion(preview))
                {
                    await Engine.CallAsync("discard");
                    Status.Text = "已取消，未删除任何对话。";
                    return;
                }
                confirming = true;
                refreshNeeded = true;
                Status.Text = "正在重新检查并删除…";
                var done = await Engine.CallAsync("confirm", ticket: preview.Ticket);
                stars.ExceptWith(done.Removed);
                SaveFavorites();
                message = $"已删除 {done.Removed.Length} 条对话及关联记录。";
            }
            finally
            {
                confirming = busy = false;
                UpdateActions();
                if (refreshNeeded) await RefreshAsync();
                if (message != null) Status.Text = message;
            }
        });
    }
}
