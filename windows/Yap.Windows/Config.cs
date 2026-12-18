using System.Text.Json;
using System.Text.Json.Serialization;

namespace Yap.Windows;

public sealed class YapConfig
{
    public string Hotkey { get; set; } = "right_alt";
    [JsonConverter(typeof(JsonStringEnumConverter))] public YapModel Model { get; set; } = YapModel.BaseEnglish;

    public static YapConfig Load(SystemSnapshot system)
    {
        try
        {
            if (File.Exists(ModelPaths.Config))
            {
                var loaded = JsonSerializer.Deserialize<YapConfig>(File.ReadAllText(ModelPaths.Config));
                if (loaded is not null && Enum.IsDefined(loaded.Model))
                {
                    try { _ = HotkeyBinding.Parse(loaded.Hotkey); }
                    catch { loaded.Hotkey = "right_alt"; }
                    return loaded;
                }
            }
        }
        catch { }
        return new YapConfig { Model = ModelCatalog.Recommend(system).Id };
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(ModelPaths.Config)!);
        var temp = ModelPaths.Config + ".part";
        File.WriteAllText(temp, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        File.Move(temp, ModelPaths.Config, true);
    }
}
