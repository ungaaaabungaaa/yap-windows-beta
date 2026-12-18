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
    string Sha256,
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
            78_000_000, 4, false, "921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f", "Smallest download and lowest memory use. Best for 4–8 GB PCs."),
        new ModelInfo(YapModel.BaseEnglish, "Whisper Base (English)", "ggml-base.en.bin",
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin",
            148_000_000, 8, false, "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002", "Balanced speed and accuracy for most Windows PCs."),
        new ModelInfo(YapModel.SmallEnglish, "Whisper Small (English)", "ggml-small.en.bin",
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin",
            466_000_000, 16, false, "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d", "Higher accuracy. Use on a PC with 16 GB RAM."),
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
