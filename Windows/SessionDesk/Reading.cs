using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace SessionDesk;

public partial class MainWindow
{
    // 和共享索引一致，正文定位忽略大小写和变音符。高亮长度按实际命中的文本计算。
    private static int MatchOffset(string text, string term, out int length) =>
        CultureInfo.InvariantCulture.CompareInfo.IndexOf(text.AsSpan(), term.AsSpan(),
            CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace, out length);

    private void ShowTranscript()
    {
        if (current == null) return;
        reading = transcript.Where(line => line.Role != "progress" || ShowProgress.IsChecked == true)
            .Select(line => new ReadingLine(line, clients[current.Client].Name)).ToArray();
        var term = Query;
        hits = !FullText || term.Length == 0 ? [] :
            reading.Index().Where(pair => pair.Item.Line.Role != "progress" && MatchOffset(pair.Item.Text, term, out _) >= 0)
                .Select(pair => pair.Index).ToArray();
        Messages.ItemsSource = reading;
        LineCount.Text = $"{reading.Length} 条消息";
        ReaderEmpty.Text = reading.Length == 0 ? "暂无可见正文" : "";
        MatchBar.Visibility = Show(hits.Length > 0);
        ShowProgress.Visibility = Show(hits.Length == 0 && transcript.Any(m => m.Role == "progress"));
        UpdateActions();
        if (hits.Length > 0) JumpToMatch(0);
        else if (reading.Length > 0) Messages.ScrollIntoView(reading[0]);
    }

    internal static T? Descendant<T>(DependencyObject? parent) where T : DependencyObject
    {
        if (parent == null) return null;
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); ++i)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            if (child is T target) return target;
            if (Descendant<T>(child) is T found) return found;
        }
        return null;
    }

    private void JumpToMatch(int index)
    {
        if (hits.Length == 0) return;
        cursor = (index + hits.Length) % hits.Length;
        HitCount.Text = $"匹配消息 {cursor + 1} / {hits.Length}";
        var target = hits[cursor];
        Messages.ScrollIntoView(reading[target]);
        var version = readVersion;
        var term = Query;
        Dispatcher.InvokeAsync(() =>
        {
            if (closed || version != readVersion || term != Query || hits.Length == 0 || hits[cursor] != target) return;
            Messages.UpdateLayout();
            var item = Messages.ItemContainerGenerator.ContainerFromIndex(target);
            if (Descendant<TextBox>(item) is not TextBox box) return;
            var offset = MatchOffset(box.Text, term, out var length);
            if (offset >= 0 && length > 0)
            {
                box.Select(offset, length);
                box.BringIntoView(box.GetRectFromCharacterIndex(offset));
            }
        }, DispatcherPriority.ContextIdle);
    }

    private void ChangeProgress(object sender, RoutedEventArgs e) => ShowTranscript();
    private void PreviousHit(object sender, RoutedEventArgs e) => JumpToMatch(cursor - 1);
    private void NextHit(object sender, RoutedEventArgs e) => JumpToMatch(cursor + 1);
    private void ScrollFirst(object sender, RoutedEventArgs e) => Descendant<ScrollViewer>(Messages)?.ScrollToTop();
    private void ScrollLast(object sender, RoutedEventArgs e) => Descendant<ScrollViewer>(Messages)?.ScrollToEnd();

    private void Copy(string text, string message)
    {
        try { Clipboard.SetText(text); Status.Text = message; }
        catch (Exception error) { ShowError("无法访问剪贴板", error); }
    }

    private void CopyMessage(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: ReadingLine line }) Copy(line.Text, "已复制消息");
    }

    private void CopySessionId(object sender, RoutedEventArgs e)
    {
        if (current != null) Copy(current.Id, "已复制会话 ID");
    }

    private void ToggleStar(object sender, RoutedEventArgs e)
    {
        if (current == null || busy) return;
        var key = current.Key;
        bool wasStarred = stars.Contains(key);
        if (wasStarred) stars.Remove(key);
        else stars.Add(key);
        try { SaveFavorites(); }
        catch (Exception error)
        {
            if (wasStarred) stars.Add(key);
            else stars.Remove(key);
            ShowError("无法保存收藏", error);
            return;
        }
        RefreshNavigation();
        Run(FilterAsync);
    }

    private void SaveFavorites()
    {
        var temp = preferences + "." + Guid.NewGuid().ToString("N");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(preferences)!);
            File.WriteAllText(temp, JsonSerializer.Serialize(stars), new UTF8Encoding(false));
            File.Move(temp, preferences, true);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }

    private async void ExportSelected(object sender, RoutedEventArgs e)
    {
        if (current == null || !Export.IsEnabled) return;
        var row = current;
        var invalid = Path.GetInvalidFileNameChars().ToHashSet();
        var name = string.Concat(row.Title.Select(c => invalid.Contains(c) ? ' ' : c)).Trim();
        var save = new SaveFileDialog
        {
            Title = "导出当前对话", DefaultExt = ".md", Filter = "Markdown 文件|*.md", AddExtension = true,
            FileName = "Session Desk - " + name[..Math.Min(60, name.Length)] + ".md"
        };
        if (save.ShowDialog(this) != true) return;
        try
        {
            var reply = await Engine.CallAsync("export", key: row.Key, includeProgress: ShowProgress.IsChecked == true);
            if (reply.Markdown == null) throw new InvalidDataException("缺少导出内容");
            await File.WriteAllTextAsync(save.FileName, reply.Markdown, new UTF8Encoding(false));
            Status.Text = "已导出 Markdown";
        }
        catch (Exception error) { ShowError("导出失败", error); }
    }

    private void RevealFile(Session row)
    {
        try
        {
            if (!File.Exists(row.Path)) throw new FileNotFoundException("会话文件已变化，请刷新。");
            var explorer = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");
            Process.Start(new ProcessStartInfo(explorer) { Arguments = $"/select,\"{row.Path}\"", UseShellExecute = false });
        }
        catch (Exception error) { ShowError("无法定位文件", error); }
    }

    private void OpenContext(object sender, ContextMenuEventArgs e)
    {
        var selected = Selected;
        if (selected.Length == 0 || busy) { e.Handled = true; return; }
        var menu = SessionList.ContextMenu!;
        menu.Items.Clear();
        void Add(string text, Action click)
        {
            var item = new MenuItem { Header = text };
            item.Click += (_, _) => click();
            menu.Items.Add(item);
        }
        if (current is Session row)
        {
            Add(stars.Contains(row.Key) ? "取消收藏" : "收藏", () => ToggleStar(this, new RoutedEventArgs()));
            Add("复制会话 ID", () => Copy(row.Id, "已复制会话 ID"));
            if (row.Resume != null) Add("复制恢复命令（PowerShell）", () => Copy(row.Resume, "已复制恢复命令"));
            Add("在文件资源管理器中显示", () => RevealFile(row));
            menu.Items.Add(new Separator());
        }
        if (selected.Any(s => !s.CanDelete)) menu.Items.Add(new MenuItem { Header = "请在原客户端删除只读会话", IsEnabled = false });
        else Add($"预览删除 {selected.Length} 条对话…", () => ReviewSelected(this, new RoutedEventArgs()));
    }

    private void OnRightClick(object sender, MouseButtonEventArgs e)
    {
        if (ItemsControl.ContainerFromElement(SessionList, e.OriginalSource as DependencyObject) is not ListBoxItem item) return;
        if (!item.IsSelected) SessionList.SelectedItem = item.DataContext;
    }

    private void ClearBatch(object sender, RoutedEventArgs e)
    {
        var first = SessionList.SelectedItems.Cast<SessionRow>().FirstOrDefault();
        SessionList.UnselectAll();
        SessionList.SelectedItem = first;
    }

    private void OnShortcut(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape && ProjectQuery.IsKeyboardFocused) { ProjectQuery.Clear(); e.Handled = true; return; }
        if (e.Key == Key.Escape && Query.Length > 0) { FindBox.Clear(); e.Handled = true; return; }
        if (Keyboard.Modifiers != ModifierKeys.Control || busy) return;
        switch (e.Key)
        {
            case Key.F: FindBox.Focus(); FindBox.SelectAll(); break;
            case Key.S: ExportSelected(this, e); break;
            case Key.R: Reload(this, e); break;
            case Key.I: ShowInfo(this, e); break;
            case Key.Delete when !FindBox.IsKeyboardFocused && !ProjectQuery.IsKeyboardFocused: ReviewSelected(this, e); break;
            default: return;
        }
        e.Handled = true;
    }
}
