using System.Windows;
using System.Windows.Controls;

namespace SessionDesk;

internal partial class ClientWindow : Window
{
    private readonly ClientRow[] items;
    public string? SelectedId => (Items.SelectedItem as ClientRow)?.Client.Id;

    public ClientWindow(ClientRow[] clients, string? selected)
    {
        items = clients;
        InitializeComponent();
        Summary.Text = $"全部来源   {items.Count(c => c.Count > 0)} / {items.Length} 个来源有记录";
        Items.ItemsSource = clients;
        Items.SelectedItem = items.FirstOrDefault(row => row.Client.Id == selected) ?? items.First();
        Items.ScrollIntoView(Items.SelectedItem);
    }

    private void Search(object sender, TextChangedEventArgs e)
    {
        if (!IsLoaded) return;
        var needle = Filter.Text.Trim();
        Items.ItemsSource = items.Where(item => item.Name.Contains(needle, StringComparison.OrdinalIgnoreCase)
            || item.Client.Id.Contains(needle, StringComparison.OrdinalIgnoreCase)).ToList();
        Items.SelectedIndex = Items.Items.Count > 0 ? 0 : -1;
    }

    private void Update(object sender, SelectionChangedEventArgs e)
    {
        var row = Items.SelectedItem as ClientRow;
        Choose.IsEnabled = row != null;
        ContentPane.Visibility = row == null ? Visibility.Hidden : Visibility.Visible;
        if (row == null) return;
        ClientName.Text = row.Name;
        ClientCount.Text = row.Count == 0 ? "未发现本地会话" : $"已识别 {row.Count} 条记录，含归档和关联对话";
        Access.Text = row.Client.CanDelete ? "支持删除预览" : "只读 · 可搜索和导出";
        Note.Text = row.Client.Note;
        Paths.ItemsSource = row.Client.Paths;
    }

    private void Accept(object sender, RoutedEventArgs e) { if (SelectedId != null) DialogResult = true; }
}
