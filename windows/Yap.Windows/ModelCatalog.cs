namespace Yap.Windows;

public enum YapModel
{
    TinyEnglish,
    BaseEnglish,
    SmallEnglish,
}

public sealed record ModelInfo(
    YapModel Id,
    string DisplayName,
    string FileName,
    string DownloadUrl,
    long DownloadBytes,
    int MinimumRamGb,
    bool RequiresAvx2,
    string Description)
{
    public string CachePath => Path.Combine(ModelPaths.Root, FileName);
}

public static class ModelCatalog
{
    public static readonly IReadOnlyList<ModelInfo> All = new[]
    {
        new ModelInfo(YapModel.TinyEnglish, "Whisper Tiny (English)", "ggml-tiny.en.bin",
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin",
            78_000_000, 4, false, "Smallest download and lowest memory use. Best for 4–8 GB PCs."),
        new ModelInfo(YapModel.BaseEnglish, "Whisper Base (English)", "ggml-base.en.bin",
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin",
            148_000_000, 8, false, "Balanced speed and accuracy for most Windows PCs."),
        new ModelInfo(YapModel.SmallEnglish, "Whisper Small (English)", "ggml-small.en.bin",
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin",
            466_000_000, 16, true, "Higher accuracy. Use on a PC with 16 GB RAM and AVX2."),
    };

    public static ModelInfo Get(YapModel model) => All.First(x => x.Id == model);

    public static ModelInfo Recommend(SystemSnapshot system)
    {
        var candidates = All.Where(model => system.CanRun(model)).ToList();
        if (candidates.Count == 0) return Get(YapModel.TinyEnglish);
        // Base is the useful default when the machine can sustain it. Small is opt-in.
        return candidates.FirstOrDefault(x => x.Id == YapModel.BaseEnglish) ?? candidates[0];
    }
}

public static class ModelPaths
{
    public static string Root => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Yap", "models");

    public static string Config => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Yap", "config.json");

    public static string History => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Yap", "history.jsonl");
}
