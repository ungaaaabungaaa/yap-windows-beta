namespace Yap.Windows;

public sealed class SettingsForm : Form
{
    private readonly YapConfig config;
    private readonly SystemSnapshot system;
    private readonly ComboBox models = new();
    private readonly TextBox hotkey = new();
    private readonly Label status = new();

    public SettingsForm(YapConfig config, SystemSnapshot system)
    {
        this.config = config; this.system = system;
        Text = "Yap"; StartPosition = FormStartPosition.CenterScreen; FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false; MinimizeBox = false; BackColor = Color.FromArgb(31, 31, 35); ForeColor = Color.White; ClientSize = new Size(520, 360);
        var title = new Label { Text = "Yap", Font = new Font("Segoe UI", 24, FontStyle.Bold), AutoSize = true, Location = new Point(32, 24), ForeColor = Color.FromArgb(255, 115, 64) };
        var subtitle = new Label { Text = "Local dictation for Windows · Beta", AutoSize = true, Location = new Point(35, 67), ForeColor = Color.LightGray };
        var hotkeyLabel = new Label { Text = "Push-to-talk key", AutoSize = true, Location = new Point(35, 112) };
        hotkey.Text = HotkeyBinding.Parse(config.Hotkey).Text; hotkey.Location = new Point(35, 136); hotkey.Width = 210;
        var help = new Label { Text = "Right Alt is recommended. Other examples: F9, Ctrl+Shift+Space.", AutoSize = true, Location = new Point(35, 166), ForeColor = Color.Silver };
        var modelLabel = new Label { Text = "Local speech model", AutoSize = true, Location = new Point(35, 205) };
        models.DropDownStyle = ComboBoxStyle.DropDownList; models.Location = new Point(35, 229); models.Width = 440;
        foreach (var model in ModelCatalog.All) models.Items.Add(model.DisplayName);
        models.SelectedIndex = Math.Max(0, Array.FindIndex(ModelCatalog.All.ToArray(), x => x.Id == config.Model));
        models.SelectedIndexChanged += (_, _) => UpdateStatus();
        status.AutoSize = true; status.MaximumSize = new Size(440, 0); status.Location = new Point(35, 264); status.ForeColor = Color.Silver; UpdateStatus();
        var save = new Button { Text = "Save", DialogResult = DialogResult.OK, Location = new Point(315, 310), Width = 160, Height = 32, BackColor = Color.FromArgb(255, 100, 58), ForeColor = Color.White, FlatStyle = FlatStyle.Flat };
        save.Click += (_, _) => Save();
        var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, Location = new Point(210, 310), Width = 95, Height = 32, FlatStyle = FlatStyle.Flat };
        Controls.AddRange(new Control[] { title, subtitle, hotkeyLabel, hotkey, help, modelLabel, models, status, save, cancel }); AcceptButton = save; CancelButton = cancel;
    }

    private void UpdateStatus()
    {
        var model = ModelCatalog.All[Math.Max(models.SelectedIndex, 0)];
        var warnings = SystemCheck.Warnings(system, model);
        status.Text = warnings.Count == 0 ? $"{model.Description}  ·  {system.RamGb} GB RAM" : string.Join(" ", warnings);
        status.ForeColor = warnings.Count == 0 ? Color.LightGreen : Color.Khaki;
    }

    private void Save()
    {
        try { config.Hotkey = HotkeyBinding.Parse(hotkey.Text).Text.ToLowerInvariant().Replace(' ', '_'); }
        catch (FormatException error) { MessageBox.Show(error.Message, "Invalid hotkey", MessageBoxButtons.OK, MessageBoxIcon.Warning); DialogResult = DialogResult.None; return; }
        config.Model = ModelCatalog.All[Math.Max(models.SelectedIndex, 0)].Id;
    }
}
