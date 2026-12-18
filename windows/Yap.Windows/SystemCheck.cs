using System.Management;
using System.Runtime.InteropServices;

namespace Yap.Windows;

public sealed record SystemSnapshot(
    int RamGb,
    int LogicalProcessors,
    bool Avx2,
    string WindowsVersion,
    string MicrophoneDevice,
    bool IsWindows)
{
    public bool CanRun(ModelInfo model) => IsWindows && RamGb >= model.MinimumRamGb && (!model.RequiresAvx2 || Avx2);

    public string Summary => $"Windows {WindowsVersion} · {RamGb} GB RAM · {LogicalProcessors} threads" +
        (Avx2 ? " · AVX2" : " · AVX2 unavailable");
}

public static class SystemCheck
{
    public static SystemSnapshot Read()
    {
        var ram = 0;
        try
        {
            using var searcher = new ManagementObjectSearcher("SELECT TotalPhysicalMemory FROM Win32_ComputerSystem");
            var value = searcher.Get().Cast<ManagementObject>().FirstOrDefault()?["TotalPhysicalMemory"];
            if (value is not null) ram = Math.Max(1, (int)Math.Round(Convert.ToDouble(value) / 1_073_741_824d));
        }
        catch { /* The app still starts if WMI is unavailable. */ }

        var avx2 = false;
        try { avx2 = System.Runtime.Intrinsics.X86.Avx2.IsSupported; } catch { }
        var microphone = "Default microphone";
        try
        {
            using var enumerator = new NAudio.CoreAudioApi.MMDeviceEnumerator();
            using var device = enumerator.GetDefaultAudioEndpoint(NAudio.CoreAudioApi.DataFlow.Capture, NAudio.CoreAudioApi.Role.Multimedia);
            microphone = device.FriendlyName;
        }
        catch { }
        return new SystemSnapshot(
            ram == 0 ? 4 : ram,
            Environment.ProcessorCount,
            avx2,
            Environment.OSVersion.Version.ToString(),
            microphone,
            RuntimeInformation.IsOSPlatform(OSPlatform.Windows));
    }

    public static IReadOnlyList<string> Warnings(SystemSnapshot system, ModelInfo model)
    {
        var warnings = new List<string>();
        if (!system.IsWindows) warnings.Add("This build only runs on Windows.");
        if (system.RamGb < model.MinimumRamGb)
            warnings.Add($"{model.DisplayName} needs about {model.MinimumRamGb} GB RAM. Choose a smaller model.");
        if (model.RequiresAvx2 && !system.Avx2)
            warnings.Add("This model needs AVX2. Use Whisper Base or Tiny on this processor.");
        return warnings;
    }
}
