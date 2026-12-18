using System.Security.Cryptography;
using Whisper.net;

namespace Yap.Windows;

public sealed class WhisperTranscriber : IDisposable
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(30) };
    private WhisperProcessor? processor;
    private WhisperFactory? factory;
    private YapModel? loaded;
    private readonly SemaphoreSlim lifecycle = new(1, 1);

    public event Action<double>? DownloadProgress;

    public async Task EnsureModelAsync(ModelInfo model, CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(ModelPaths.Root);
        if (loaded == model.Id && processor is not null) return;
        var valid = await Task.Run(() => IsValidCache(model), cancellationToken).ConfigureAwait(false);
        if (!valid) await DownloadModelAsync(model, cancellationToken).ConfigureAwait(false);
        await lifecycle.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (loaded == model.Id && processor is not null) return;
            var newFactory = await Task.Run(() => WhisperFactory.FromPath(model.CachePath), cancellationToken).ConfigureAwait(false);
            var newProcessor = await Task.Run(() => newFactory.CreateBuilder().WithLanguage("en").Build(), cancellationToken).ConfigureAwait(false);
            var oldProcessor = processor; var oldFactory = factory;
            processor = newProcessor; factory = newFactory; loaded = model.Id;
            oldProcessor?.Dispose(); oldFactory?.Dispose();
        }
        finally { lifecycle.Release(); }
    }

    public async Task<string> TranscribeAsync(string wavPath, CancellationToken cancellationToken)
    {
        if (!File.Exists(wavPath) || new FileInfo(wavPath).Length < 64) return string.Empty;
        await lifecycle.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            var active = processor ?? throw new InvalidOperationException("The speech model is not loaded.");
            return await Task.Run(async () =>
            {
                var words = new List<string>();
                await using var audio = File.OpenRead(wavPath);
                await foreach (var segment in active.ProcessAsync(audio, cancellationToken)) words.Add(segment.Text.Trim());
                return string.Join(" ", words).Trim();
            }, cancellationToken).ConfigureAwait(false);
        }
        finally { lifecycle.Release(); try { File.Delete(wavPath); } catch { } }
    }

    private static bool IsValidCache(ModelInfo model)
    {
        if (!File.Exists(model.CachePath)) return false;
        var size = new FileInfo(model.CachePath).Length;
        if (size < model.DownloadBytes * .95) return false;
        var hashPath = model.CachePath + ".sha256";
        if (!File.Exists(hashPath)) return false;
        try
        {
            using var stream = File.OpenRead(model.CachePath);
            var actual = Convert.ToHexString(SHA256.HashData(stream));
            return string.Equals(actual, model.Sha256, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(actual, File.ReadAllText(hashPath).Trim(), StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    private async Task DownloadModelAsync(ModelInfo model, CancellationToken cancellationToken)
    {
        var partial = model.CachePath + ".part";
        try
        {
            using var response = await Http.GetAsync(model.DownloadUrl, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
            var expected = response.Content.Headers.ContentLength;
            await using var source = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
            await using var output = File.Create(partial);
            var buffer = new byte[128 * 1024]; long read = 0;
            while (true)
            {
                var count = await source.ReadAsync(buffer, cancellationToken).ConfigureAwait(false);
                if (count == 0) break;
                await output.WriteAsync(buffer.AsMemory(0, count), cancellationToken).ConfigureAwait(false); read += count;
                DownloadProgress?.Invoke(expected is > 0 ? Math.Clamp((double)read / expected.Value, 0, .99) : Math.Clamp((double)read / model.DownloadBytes, 0, .99));
            }
            if (read < model.DownloadBytes * .95 || expected is > 0 && read != expected.Value)
                throw new InvalidDataException("The model download ended before all bytes arrived.");
            output.Close();
            var hash = await Task.Run(() =>
            {
                using var stream = File.OpenRead(partial);
                return Convert.ToHexString(SHA256.HashData(stream));
            }, cancellationToken).ConfigureAwait(false);
            if (!string.Equals(hash, model.Sha256, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The model checksum does not match the pinned release.");
            File.Move(partial, model.CachePath, true);
            await File.WriteAllTextAsync(model.CachePath + ".sha256", hash, cancellationToken).ConfigureAwait(false);
            DownloadProgress?.Invoke(1);
        }
        catch { try { File.Delete(partial); } catch { } throw; }
    }

    public void Dispose()
    {
        if (!lifecycle.Wait(TimeSpan.FromSeconds(2))) return;
        try { processor?.Dispose(); factory?.Dispose(); processor = null; factory = null; loaded = null; }
        finally { lifecycle.Release(); lifecycle.Dispose(); }
    }
}
