using NAudio.CoreAudioApi;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace Yap.Windows;

public sealed class AudioRecorder : IDisposable
{
    private readonly object gate = new();
    private WasapiCapture? input;
    private WaveFileWriter? writer;
    private string? rawPath;

    public void Start()
    {
        lock (gate)
        {
            if (input is not null) return;
            var tempDir = Path.Combine(Path.GetTempPath(), "Yap");
            Directory.CreateDirectory(tempDir);
            var candidatePath = Path.Combine(tempDir, $"take-{Guid.NewGuid():N}.wav");
            WasapiCapture? candidate = null;
            WaveFileWriter? candidateWriter = null;
            try
            {
                candidate = new WasapiCapture(GetDefaultCaptureDevice());
                // Capture in the device's native format. We resample after capture because
                // Bluetooth and USB devices often reject a forced 16 kHz mono format.
                candidateWriter = new WaveFileWriter(candidatePath, candidate.WaveFormat);
                candidate.DataAvailable += OnDataAvailable;
                candidate.StartRecording();
                input = candidate;
                writer = candidateWriter;
                rawPath = candidatePath;
            }
            catch
            {
                candidate?.Dispose(); candidateWriter?.Dispose();
                TryDelete(candidatePath);
                throw;
            }
        }
    }

    public async Task<string?> StopAsync(CancellationToken cancellationToken = default)
    {
        WasapiCapture? current;
        WaveFileWriter? currentWriter;
        string? source;
        lock (gate)
        {
            current = input; currentWriter = writer; source = rawPath;
            input = null; writer = null; rawPath = null;
        }
        if (current is null || currentWriter is null || source is null) return null;
        try
        {
            await Task.Run(() =>
            {
                try { current.StopRecording(); } finally { current.Dispose(); currentWriter.Dispose(); }
            }, cancellationToken);
        }
        catch
        {
            try { current.StopRecording(); } catch { }
            current.Dispose(); currentWriter.Dispose(); TryDelete(source); throw;
        }
        if (!File.Exists(source) || new FileInfo(source).Length < 256) { TryDelete(source); return null; }
        var output = Path.ChangeExtension(source, ".16k.wav");
        try
        {
            await Task.Run(() => ResampleToWhisper(source, output), cancellationToken);
            if (!File.Exists(output) || new FileInfo(output).Length < 9_600) { TryDelete(source); TryDelete(output); return null; }
            TryDelete(source);
            return output;
        }
        catch
        {
            TryDelete(source); TryDelete(output); throw;
        }
    }

    public void StopWithoutTranscription()
    {
        WasapiCapture? current; WaveFileWriter? currentWriter; string? source;
        lock (gate) { current = input; currentWriter = writer; source = rawPath; input = null; writer = null; rawPath = null; }
        if (current is null) return;
        try { current.StopRecording(); } finally { current.Dispose(); currentWriter?.Dispose(); TryDelete(source); }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        lock (gate) { writer?.Write(e.Buffer, 0, e.BytesRecorded); }
    }

    private static void ResampleToWhisper(string source, string destination)
    {
        using var reader = new AudioFileReader(source);
        ISampleProvider provider = reader;
        if (provider.WaveFormat.Channels > 1)
            provider = new DownmixSampleProvider(provider);
        if (provider.WaveFormat.SampleRate != 16_000)
            provider = new WdlResamplingSampleProvider(provider, 16_000);
        using var output = new WaveFileWriter(destination, new WaveFormat(16_000, 16, 1));
        var converter = new SampleToWaveProvider16(provider);
        var bytes = new byte[32_000];
        int read;
        while ((read = converter.Read(bytes, 0, bytes.Length)) > 0) output.Write(bytes, 0, read);
    }

    private static MMDevice GetDefaultCaptureDevice()
    {
        using var enumerator = new MMDeviceEnumerator();
        return enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Multimedia);
    }

    private static void TryDelete(string? path) { if (!string.IsNullOrEmpty(path)) try { File.Delete(path); } catch { } }
    public void Dispose() => StopWithoutTranscription();

    private sealed class DownmixSampleProvider : ISampleProvider
    {
        private readonly ISampleProvider source;
        private readonly int channels;
        private float[] sourceBuffer = Array.Empty<float>();
        public WaveFormat WaveFormat { get; }
        public DownmixSampleProvider(ISampleProvider source)
        {
            this.source = source; channels = source.WaveFormat.Channels;
            WaveFormat = NAudio.Wave.WaveFormat.CreateIeeeFloatWaveFormat(source.WaveFormat.SampleRate, 1);
        }
        public int Read(float[] buffer, int offset, int count)
        {
            var sourceCount = count * channels;
            if (sourceBuffer.Length < sourceCount) sourceBuffer = new float[sourceCount];
            var read = source.Read(sourceBuffer, 0, sourceCount);
            var frames = read / channels;
            for (var frame = 0; frame < frames; frame++)
            {
                var sum = 0f;
                for (var channel = 0; channel < channels; channel++) sum += sourceBuffer[frame * channels + channel];
                buffer[offset + frame] = sum / channels;
            }
            return frames;
        }
    }
}
