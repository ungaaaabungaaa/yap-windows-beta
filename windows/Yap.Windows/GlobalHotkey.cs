using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Yap.Windows;

public sealed class GlobalHotkey : IDisposable
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_KEYUP = 0x0101;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_SYSKEYUP = 0x0105;
    private const int HC_ACTION = 0;
    private const uint LLKHF_INJECTED = 0x10;
    private readonly HotkeyBinding binding;
    private readonly HashSet<int> down = new();
    private readonly LowLevelKeyboardProc callback;
    private IntPtr hook;
    private bool capturing;
    private bool handsFree;
    private bool pendingStop;
    private DateTime lastReleaseUtc;
    private CancellationTokenSource? grace;

    public event Action? Started;
    public event Action? Stopped;
    public event Action? HandsFreeStarted;
    public event Action? Cancelled;
    public bool IsCapturing => capturing;

    public GlobalHotkey(HotkeyBinding binding)
    {
        this.binding = binding;
        callback = HookCallback;
    }

    public void Start()
    {
        if (hook != IntPtr.Zero) return;
        using var process = Process.GetCurrentProcess();
        using var module = process.MainModule!;
        hook = SetWindowsHookEx(WH_KEYBOARD_LL, callback, GetModuleHandle(module.ModuleName), 0);
        if (hook == IntPtr.Zero) throw new InvalidOperationException($"Windows keyboard hook failed ({Marshal.GetLastWin32Error()}).");
    }

    public void Cancel()
    {
        grace?.Cancel();
        // Cancel is different from release. Do not send the partial take to transcription.
        capturing = false; handsFree = false; pendingStop = false;
        Cancelled?.Invoke();
    }

    private IntPtr HookCallback(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code == HC_ACTION)
        {
            var data = Marshal.PtrToStructure<KbdLlHookStruct>(lParam);
            var message = wParam.ToInt32();
            var isDown = message is WM_KEYDOWN or WM_SYSKEYDOWN;
            var isUp = message is WM_KEYUP or WM_SYSKEYUP;
            if ((data.Flags & LLKHF_INJECTED) == 0 && (isDown || isUp))
            {
                if (isDown) down.Add((int)data.VkCode); else down.Remove((int)data.VkCode);
                var wasCapturing = capturing;
                HandleTransition(isDown, isUp, (int)data.VkCode);
                if ((capturing || wasCapturing) && binding.VirtualKeys.Contains((int)data.VkCode)) return (IntPtr)1;
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    private void HandleTransition(bool isDown, bool isUp, int key)
    {
        var matches = binding.VirtualKeys.All(down.Contains);
        if (isDown && matches)
        {
            if (handsFree && !pendingStop)
            {
                // A fresh tap stops hands-free mode. Escape remains the hard cancel.
                capturing = false; handsFree = false; Stopped?.Invoke(); return;
            }
            if (pendingStop && (DateTime.UtcNow - lastReleaseUtc).TotalMilliseconds <= 360)
            {
                grace?.Cancel(); pendingStop = false; handsFree = true;
                HandsFreeStarted?.Invoke();
                return;
            }
            if (!capturing) { capturing = true; handsFree = false; pendingStop = false; Started?.Invoke(); }
        }
        if (isUp && capturing && !handsFree && !matches && binding.VirtualKeys.Contains(key))
        {
            // A short grace supports double-tap hands-free while preserving the final phoneme.
            pendingStop = true; lastReleaseUtc = DateTime.UtcNow;
            grace?.Cancel(); grace = new CancellationTokenSource();
            var token = grace.Token;
            _ = Task.Run(async () =>
            {
                try { await Task.Delay(360, token); } catch { return; }
                if (token.IsCancellationRequested || !capturing || handsFree) return;
                capturing = false; pendingStop = false; Stopped?.Invoke();
            });
        }
        if (isDown && key == 0x1B && capturing) Cancel();
    }

    public void StopHandsFree() => Cancel();

    public void Dispose()
    {
        grace?.Cancel();
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }

    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)] private struct KbdLlHookStruct { public uint VkCode; public uint ScanCode; public uint Flags; public uint Time; public UIntPtr ExtraInfo; }
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc callback, IntPtr module, uint threadId);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string? name);
}
