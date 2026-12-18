using NAudio.Wave;

namespace Yap.Windows;

public sealed class AudioRecorder : IDisposable
{
    private WasapiCapture? input;
    private WaveFileWriter? writer;
    private string? path;

    public void Start()
    {
        if (input is not null) return;
        Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "Yap"));
        path = Path.Combine(Path.GetTempPath(), "Yap", $"take-{Guid.NewGuid():N}.wav");
        writer = new WaveFileWriter(path, new WaveFormat(16_000, 16, 1));
        input = new WasapiCapture { WaveFormat = new WaveFormat(16_000, 16, 1) };
        input.DataAvailable += (_, e) => writer?.Write(e.Buffer, 0, e.BytesRecorded);
        input.StartRecording();
    }

    public string? Stop()
    {
        var current = input;
        input = null;
        if (current is null) return null;
        current.StopRecording(); current.Dispose();
        writer?.Dispose(); writer = null;
        var result = path; path = null;
        return result;
    }

    public void Dispose() => Stop();
}
