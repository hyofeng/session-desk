using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using static SessionDesk.Smoke.TestProfile;

namespace SessionDesk.Smoke;

internal static class Program
{
    private static string output = "";
    private static int exitStatus = 1;

    [STAThread]
    public static int Main(string[] args)
    {
        output = Path.GetFullPath(args[0]);
        Directory.CreateDirectory(output);
        using var profile = new TestProfile();
        var host = Path.Combine(AppContext.BaseDirectory, "engine", "SessionDeskHost.exe");
        Task.Run(() => profile.VerifyAsync(host)).WaitAsync(TimeSpan.FromSeconds(90)).GetAwaiter().GetResult();
        var app = new App();
        app.InitializeComponent();
        app.StartupUri = new Uri("/SessionDesk;component/MainWindow.xaml", UriKind.Relative);
        app.Startup += (_, _) => app.Dispatcher.InvokeAsync(RunUi, DispatcherPriority.ApplicationIdle);
        app.Run();
        return exitStatus;
    }

    private static async void RunUi()
    {
        try
        {
            await Until(() => Application.Current.MainWindow is MainWindow { IsLoaded: true });
            var window = (MainWindow)Application.Current.MainWindow;
            var list = Find<ListBox>(window, "SessionList");
            await Until(() => list.Items.Count == 3 && Find<ListBox>(window, "Messages").Items.Count == 2);
            Check(Find<Button>(window, "AllSources").Content.ToString()!.Contains("19"), "未识别全部来源");
            window.WindowState = WindowState.Normal;
            window.Width = 1280;
            window.Height = 780;
            var row = list.Items.Cast<SessionRow>().Single(r => r.Session.Id == "demo-001");
            list.SelectedItem = row;
            await Until(() => Find<TextBlock>(window, "ConversationTitle").Text == row.Session.Title && Find<Button>(window, "Export").IsEnabled);
            Paint(window, "reader.png");
            var sources = Find<ListBox>(window, "Sources");
            sources.SelectedItem = sources.Items.Cast<Choice>().Single(c => c.Id == "copilot");
            await Until(() => list.Items.Count == 1 && !Find<Button>(window, "Remove").IsEnabled);
            Check(Find<TextBlock>(window, "Origin").Text.Contains("只读"), "只读状态未显示");
            Click(window, "ResetSource");
            await Until(() => list.Items.Count == 3);
            var query = Find<TextBox>(window, "FindBox");
            var full = Find<System.Windows.Controls.Primitives.ToggleButton>(window, "SearchBody");
            full.IsChecked = true;
            full.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            query.Text = "端到端验收";
            await Until(() => list.Items.Count == 1 && Find<TextBlock>(window, "HitCount").Text.EndsWith("/ 1"));
            window.Width = 1020;
            window.Height = 605;
            await Task.Delay(200);
            Paint(window, "compact-search.png");
            query.Clear();
            await Until(() => list.Items.Count == 3);
            var sourceWindow = CheckSources();
            Click(window, "AllSources");
            await sourceWindow;
            await Until(() => list.Items.Count == 2);
            list.SelectAll();
            await Until(() => Find<Button>(window, "Remove").IsEnabled && Find<DockPanel>(window, "BatchBar").IsVisible);
            var reviewWindow = CheckReview();
            Click(window, "Remove");
            await reviewWindow;
            await Until(() => Find<TextBlock>(window, "Status").Text.Contains("已取消"));
            Check(list.Items.Count == 2, "取消后不应清理会话");
            Console.WriteLine("WPF checks passed: reader, source filters, read-only protection, search, narrow layout, source directory, batch review and cancel.");
            exitStatus = 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); }
        finally { Application.Current.Shutdown(); }
    }

    private static async Task CheckSources()
    {
        await Until(() => Application.Current.Windows.OfType<ClientWindow>().Any(w => w.IsVisible));
        var dialog = Application.Current.Windows.OfType<ClientWindow>().Single();
        try
        {
            var items = Find<ListBox>(dialog, "Items");
            Check(items.Items.Count == 19, "来源面板数量错误");
            Find<TextBox>(dialog, "Filter").Text = "Kimi";
            await Until(() => items.Items.Count == 1);
            Paint(dialog, "clients.png");
            Click(dialog, "Choose");
        }
        finally { if (dialog.IsVisible) dialog.Close(); }
    }

    private static async Task CheckReview()
    {
        await Until(() => Application.Current.Windows.OfType<DetailDialog>().Any(w => w.IsVisible));
        var dialog = Application.Current.Windows.OfType<DetailDialog>().Single();
        try
        {
            Check(dialog.Title == "核对删除范围", "未打开删除确认");
            Paint(dialog, "review.png");
        }
        finally { dialog.Close(); }
    }

    private static void Paint(Window window, string file)
    {
        window.UpdateLayout();
        var bitmap = new RenderTargetBitmap((int)window.ActualWidth, (int)window.ActualHeight, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(window);
        var png = new PngBitmapEncoder();
        png.Frames.Add(BitmapFrame.Create(bitmap));
        using var stream = File.Create(Path.Combine(output, file));
        png.Save(stream);
        Check(stream.Length > 4000, "窗口没有绘制内容");
    }

    private static T Find<T>(Window window, string name) where T : FrameworkElement =>
        (T)(window.FindName(name) ?? throw new InvalidOperationException($"控件不存在 {name}"));

    private static void Click(Window window, string name)
    {
        var button = Find<Button>(window, name);
        Check(button.IsEnabled, $"控件不可用 {name}");
        button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    }

    private static async Task Until(Func<bool> condition, [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(condition))] string? message = null)
    {
        for (int iteration = 0; iteration < 300; ++iteration)
        {
            if (condition()) return;
            await Task.Delay(50);
        }
        throw new TimeoutException(message);
    }
}
