using System.Runtime.InteropServices;

namespace Yap.Windows;

public sealed record SystemSnapshot(
    int RamGb,
    int LogicalProcessors,
    bool Avx2,
    string WindowsVersion,
    string MicrophoneDevice,
    bool HasMicrophone,
    bool IsWindows)
{
    public bool CanRun(ModelInfo model) => IsWindows && HasMicrophone && RamGb >= model.MinimumRamGb && (!model.RequiresAvx2 || Avx2);
    public string Summary => $"Windows {WindowsVersion} · {RamGb} GB RAM · {LogicalProcessors} threads" + (Avx2 ? " · AVX2" : " · AVX2 unavailable");
}

public static class SystemCheck
{
    public static SystemSnapshot Read()
    {
        var memory = new MemoryStatusEx { Length = (uint)Marshal.SizeOf<MemoryStatusEx>() };
        var ram = GlobalMemoryStatusEx(ref memory) ? (int)Math.Ceiling(memory.TotalPhys / 1_073_741_824d) : 4;
        var microphone = "No microphone found";
        var hasMicrophone = false;
        try
        {
            using var enumerator = new NAudio.CoreAudioApi.MMDeviceEnumerator();
            using var device = enumerator.GetDefaultAudioEndpoint(NAudio.CoreAudioApi.DataFlow.Capture, NAudio.CoreAudioApi.Role.Multimedia);
            microphone = device.FriendlyName; hasMicrophone = true;
        }
        catch { }
        var avx2 = System.Runtime.Intrinsics.X86.Avx2.IsSupported;
        return new SystemSnapshot(ram, Environment.ProcessorCount, avx2, Environment.OSVersion.Version.ToString(), microphone, hasMicrophone, RuntimeInformation.IsOSPlatform(OSPlatform.Windows));
    }

    public static IReadOnlyList<string> Warnings(SystemSnapshot system, ModelInfo model)
    {
        var warnings = new List<string>();
        if (!system.IsWindows) warnings.Add("This build only runs on Windows.");
        if (Environment.OSVersion.Version < new Version(10, 0, 17763)) warnings.Add("Yap needs Windows 10 version 1809 or newer.");
        if (!system.HasMicrophone) warnings.Add("No microphone is available. Allow Yap microphone access in Windows Settings.");
        if (system.RamGb < model.MinimumRamGb) warnings.Add($"{model.DisplayName} needs about {model.MinimumRamGb} GB RAM. Choose a smaller model.");
        if (model.RequiresAvx2 && !system.Avx2) warnings.Add("This model needs AVX2. Use Whisper Base or Tiny on this processor.");
        return warnings;
    }

    [StructLayout(LayoutKind.Sequential)] private struct MemoryStatusEx
    {
        public uint Length, MemoryLoad; public ulong TotalPhys, AvailPhys, TotalPageFile, AvailPageFile, TotalVirtual, AvailVirtual, AvailExtendedVirtual;
    }
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GlobalMemoryStatusEx(ref MemoryStatusEx buffer);
}
