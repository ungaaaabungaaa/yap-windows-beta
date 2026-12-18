namespace Yap.Windows;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        using var instance = new Mutex(true, "Yap.Windows.SingleInstance", out var created);
        if (!created) return;
        ApplicationConfiguration.Initialize();
        Application.Run(new YapApplication());
    }
}
