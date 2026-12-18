using System.Net.Http;
using Whisper.net;

namespace Yap.Windows;

public sealed class WhisperTranscriber : IDisposable
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(30) };
    private WhisperProcessor? processor;
    private WhisperFactory? factory;
    private YapModel? loaded;

    public event Action<double>? DownloadProgress;

    public async Task EnsureModelAsync(ModelInfo model, CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(ModelPaths.Root);
        if (!File.Exists(model.CachePath) || new FileInfo(model.CachePath).Length < model.DownloadBytes * .8)
        {
            var partial = model.CachePath + ".part";
            await using var response = await Http.GetStreamAsync(model.DownloadUrl, cancellationToken);
            await using var output = File.Create(partial);
            var buffer = new byte[128 * 1024]; long read = 0;
            while (true)
            {
                var count = await response.ReadAsync(buffer, cancellationToken);
                if (count == 0) break;
                await output.WriteAsync(buffer.AsMemory(0, count), cancellationToken);
                read += count;
                DownloadProgress?.Invoke(Math.Clamp((double)read / model.DownloadBytes, 0, .99));
            }
            output.Close(); File.Move(partial, model.CachePath, true); DownloadProgress?.Invoke(1);
        }
        if (loaded == model.Id) return;
        processor?.Dispose(); factory?.Dispose();
        factory = WhisperFactory.FromPath(model.CachePath);
        processor = factory.CreateBuilder().WithLanguage("en").Build();
        loaded = model.Id;
    }

    public async Task<string> TranscribeAsync(string wavPath, CancellationToken cancellationToken)
    {
        if (processor is null) throw new InvalidOperationException("The speech model is not loaded.");
        var words = new List<string>();
        await using var audio = File.OpenRead(wavPath);
        await foreach (var segment in processor.ProcessAsync(audio, cancellationToken))
            words.Add(segment.Text.Trim());
        try { File.Delete(wavPath); } catch { }
        return string.Join(" ", words).Trim();
    }
    public void Dispose() { processor?.Dispose(); factory?.Dispose(); }
}

