using System.Drawing.Drawing2D;

namespace Yap.Windows;

public sealed class YapApplication : ApplicationContext
{
    private readonly SystemSnapshot system;
    private readonly YapConfig config;
    private readonly NotifyIcon tray;
    private readonly StatusPill pill;
    private readonly GlobalHotkey hotkey;
    private readonly AudioRecorder recorder = new();
    private readonly WhisperTranscriber transcriber = new();
    private readonly CancellationTokenSource lifetime = new();
    private string? takePath;
    private bool downloading;

    public YapApplication()
    {
        system = SystemCheck.Read();
        config = YapConfig.Load(system);
        HotkeyBinding binding;
        try { binding = HotkeyBinding.Parse(config.Hotkey); }
        catch { binding = HotkeyBinding.Parse("right_alt"); config.Hotkey = "right_alt"; config.Save(); }

        pill = new StatusPill();
        tray = new NotifyIcon
        {
            Icon = SystemIcons.Application,
            Visible = true,
            Text = "Yap — ready",
            ContextMenuStrip = BuildMenu(),
        };
        tray.DoubleClick += (_, _) => ShowSettings();
        hotkey = new GlobalHotkey(binding);
        hotkey.Started += () => OnUi(BeginTake);
        hotkey.Stopped += () => OnUi(EndTake);
        hotkey.HandsFreeStarted += () => OnUi(() => pill.SetState("Hands-free · listening", Color.FromArgb(255, 115, 64)));
        hotkey.Cancelled += () => OnUi(CancelTake);
        hotkey.Start();
        Application.ApplicationExit += (_, _) => DisposeAll();
        pill.SetState($"Ready · hold {binding.Text}", Color.FromArgb(44, 44, 48));
    }

    private ContextMenuStrip BuildMenu()
    {
        var menu = new ContextMenuStrip { Renderer = new ToolStripProfessionalRenderer(new YapColors()) };
        menu.Items.Add("Yap", null, (_, _) => ShowSettings()).Font = new Font("Segoe UI", 10, FontStyle.Bold);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add($"Hold {config.Hotkey.Replace('_', ' ')} to dictate", null, null).Enabled = false;
        menu.Items.Add("Choose model…", null, (_, _) => ShowSettings());
        menu.Items.Add("System check…", null, (_, _) => ShowSystemCheck());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Quit Yap", null, (_, _) => ExitThread());
        return menu;
    }

    private void OnUi(Action action) { if (pill.IsDisposed) return; if (pill.InvokeRequired) pill.BeginInvoke(action); else action(); }

    private void BeginTake()
    {
        if (downloading) { hotkey.Cancel(); return; }
        try
        {
            recorder.Start();
            takePath = null;
            pill.SetState("Listening…", Color.FromArgb(255, 92, 54));
            tray.Text = "Yap — listening";
        }
        catch (Exception error) { pill.SetState($"Microphone unavailable", Color.Firebrick); tray.Text = "Yap — microphone unavailable"; MessageBox.Show(error.Message, "Yap", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
    }

    private async void EndTake()
    {
        if (takePath is not null) return;
        takePath = recorder.Stop();
        if (takePath is null) return;
        pill.SetState("Thinking…", Color.FromArgb(198, 83, 49));
        var model = ModelCatalog.Get(config.Model);
        var warnings = SystemCheck.Warnings(system, model);
        if (warnings.Count > 0) { pill.SetState("Model needs attention", Color.Firebrick); MessageBox.Show(string.Join("\n", warnings), "Yap model check", MessageBoxButtons.OK, MessageBoxIcon.Warning); CleanupTake(); return; }
        try
        {
            downloading = true;
            await transcriber.EnsureModelAsync(model, lifetime.Token);
            var text = await transcriber.TranscribeAsync(takePath, lifetime.Token);
            if (!string.IsNullOrWhiteSpace(text)) { TextInserter.Paste(text); AppendHistory(text); }
            pill.SetState("Ready", Color.FromArgb(44, 44, 48)); tray.Text = "Yap — ready";
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { pill.SetState("Transcription failed", Color.Firebrick); tray.Text = "Yap — transcription failed"; MessageBox.Show(error.Message, "Yap", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        finally { downloading = false; CleanupTake(); }
    }

    private void CancelTake() { recorder.Stop(); CleanupTake(); pill.SetState("Ready", Color.FromArgb(44, 44, 48)); tray.Text = "Yap — ready"; }
    private void CleanupTake() { if (takePath is not null) { try { File.Delete(takePath); } catch { } takePath = null; } }
    private void AppendHistory(string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(ModelPaths.History)!);
        File.AppendAllText(ModelPaths.History, $"{{\"at\":\"{DateTimeOffset.UtcNow:O}\",\"text\":{System.Text.Json.JsonSerializer.Serialize(text)}}}\n");
    }

    private void ShowSystemCheck() => MessageBox.Show($"{system.Summary}\nMicrophone: {system.MicrophoneDevice}\n\nRecommended model: {ModelCatalog.Recommend(system).DisplayName}", "Yap system check", MessageBoxButtons.OK, MessageBoxIcon.Information);

    private void ShowSettings()
    {
        using var settings = new SettingsForm(config, system);
        if (settings.ShowDialog() == DialogResult.OK)
        {
            config.Save();
            MessageBox.Show("Restart Yap to apply a changed hotkey. The model choice applies to the next take.", "Yap", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    private void DisposeAll()
    {
        lifetime.Cancel(); hotkey.Dispose(); recorder.Dispose(); transcriber.Dispose(); tray.Visible = false; tray.Dispose(); pill.Dispose();
    }

    protected override void ExitThreadCore() { DisposeAll(); base.ExitThreadCore(); }
}

public sealed class YapColors : ProfessionalColorTable
{
    public override Color MenuBorder => Color.FromArgb(70, 70, 75);
    public override Color MenuItemSelected => Color.FromArgb(255, 100, 58);
    public override Color ToolStripDropDownBackground => Color.FromArgb(31, 31, 35);
}

public sealed class StatusPill : Form
{
    private readonly Label label = new();
    public StatusPill()
    {
        FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; TopMost = true; StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(31, 31, 35); ForeColor = Color.White; Padding = new Padding(15, 8, 15, 8);
        label.AutoSize = true; Font = new Font("Segoe UI", 9, FontStyle.Regular); Dock = DockStyle.Fill; TextAlign = ContentAlignment.MiddleCenter;
        Controls.Add(label); Width = 260; Height = 40;
        var area = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 720);
        Location = new Point(area.Right - Width - 24, area.Bottom - Height - 24);
        Region = new Region(RoundedRectangle(new Rectangle(0, 0, Width, Height), 20));
        Show();
    }
    public void SetState(string text, Color color) { label.Text = text; label.ForeColor = color; label.Font = new Font("Segoe UI", 9, FontStyle.Regular); }
    protected override void OnPaintBackground(PaintEventArgs e) { using var brush = new SolidBrush(Color.FromArgb(31, 31, 35)); e.Graphics.FillPath(brush, RoundedRectangle(ClientRectangle, 20)); }
    private static GraphicsPath RoundedRectangle(Rectangle bounds, int radius) { var p = new GraphicsPath(); p.AddArc(bounds.X, bounds.Y, radius, radius, 180, 90); p.AddArc(bounds.Right - radius, bounds.Y, radius, radius, 270, 90); p.AddArc(bounds.Right - radius, bounds.Bottom - radius, radius, radius, 0, 90); p.AddArc(bounds.X, bounds.Bottom - radius, radius, radius, 90, 90); p.CloseFigure(); return p; }
}
