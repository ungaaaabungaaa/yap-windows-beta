using System.Text.Json;

namespace Yap.Windows;

public sealed class YapConfig
{
    public string Hotkey { get; set; } = "right_alt";
    public YapModel Model { get; set; } = YapModel.BaseEnglish;
    public bool StartWithWindows { get; set; }

    public static YapConfig Load(SystemSnapshot system)
    {
        try
        {
            if (File.Exists(ModelPaths.Config))
            {
                var loaded = JsonSerializer.Deserialize<YapConfig>(File.ReadAllText(ModelPaths.Config));
                if (loaded is not null) return loaded;
            }
        }
        catch { }
        return new YapConfig { Model = ModelCatalog.Recommend(system).Id };
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(ModelPaths.Config)!);
        File.WriteAllText(ModelPaths.Config, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
    }
}
