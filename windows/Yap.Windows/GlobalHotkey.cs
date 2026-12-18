using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;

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
    private const int Escape = 0x1B;
    private readonly HotkeyBinding binding;
    private readonly HashSet<int> down = new();
    private readonly HashSet<int> suppressedDown = new();
    private readonly LowLevelKeyboardProc callback;
    private readonly object gate = new();
    private System.Threading.Timer? grace;
    private IntPtr hook;
    private bool capturing;
    private bool handsFree;
    private bool pendingStop;
    private DateTime lastReleaseUtc;
    private DateTime pressStartedUtc;
    private bool altGrCandidate;
    private int activationKey;

    public event Action? Started;
    public event Action? Stopped;
    public event Action? HandsFreeStarted;
    public event Action? Cancelled;

    public GlobalHotkey(HotkeyBinding binding)
    {
        this.binding = binding;
        callback = HookCallback;
        SystemEvents.SessionSwitch += OnSessionSwitch;
        SystemEvents.PowerModeChanged += OnPowerModeChanged;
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
        lock (gate)
        {
            grace?.Dispose(); grace = null;
            capturing = false; handsFree = false; pendingStop = false;
            // Keep suppressedDown until matching key-up events arrive.
        }
        Cancelled?.Invoke();
    }

    private IntPtr HookCallback(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code != HC_ACTION) return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        var data = Marshal.PtrToStructure<KbdLlHookStruct>(lParam);
        if ((data.Flags & LLKHF_INJECTED) != 0) return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        var message = wParam.ToInt32();
        var isDown = message is WM_KEYDOWN or WM_SYSKEYDOWN;
        var isUp = message is WM_KEYUP or WM_SYSKEYUP;
        if (!isDown && !isUp) return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        var key = (int)data.VkCode;
        var suppress = false;
        lock (gate)
        {
            if (isDown)
            {
                var repeat = !down.Add(key);
                suppress = suppressedDown.Contains(key);
                if (!repeat) HandleKeyDown(key);
                suppress = suppress || suppressedDown.Contains(key);
            }
            else
            {
                down.Remove(key);
                suppress = suppressedDown.Remove(key);
                HandleKeyUp(key, suppress);
            }
            if (key == Escape && capturing)
            {
                suppressedDown.Add(key); suppress = true;
                capturing = false; handsFree = false; pendingStop = false;
                grace?.Dispose(); grace = null;
                Cancelled?.Invoke();
            }
        }
        return suppress ? (IntPtr)1 : CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    private void HandleKeyDown(int key)
    {
        if (key == 0xA2 && binding.PrimaryKey == 0xA5) { altGrCandidate = true; return; }
        if (key == 0xA5 && altGrCandidate && binding.PrimaryKey == 0xA5)
        {
            // AltGr is reported as LCtrl followed by RAlt. Do not treat the pair as Right Alt.
            altGrCandidate = false; return;
        }
        var matches = binding.Matches(down);
        if (!matches) return;
        if (handsFree && !pendingStop)
        {
            suppressedDown.Add(key);
            capturing = false; handsFree = false; Stopped?.Invoke(); return;
        }
        if (pendingStop && (DateTime.UtcNow - lastReleaseUtc).TotalMilliseconds <= 360)
        {
            grace?.Dispose(); grace = null; pendingStop = false; handsFree = true; HandsFreeStarted?.Invoke(); return;
        }
        if (!capturing)
        {
            capturing = true; handsFree = false; pendingStop = false; pressStartedUtc = DateTime.UtcNow;
            // Suppress only the key that activated the take. Modifier keys that were pressed
            // before a chord matched keep their normal key-up pair.
            activationKey = key;
            suppressedDown.Add(key);
            Started?.Invoke();
        }
    }

    private void HandleKeyUp(int key, bool wasSuppressed)
    {
        altGrCandidate = false;
        if (!capturing || handsFree || key != activationKey || !wasSuppressed) return;
        var releasedAt = DateTime.UtcNow;
        if ((releasedAt - pressStartedUtc).TotalMilliseconds > 350)
        {
            capturing = false; pendingStop = false; grace?.Dispose(); grace = null; Stopped?.Invoke(); return;
        }
        pendingStop = true; lastReleaseUtc = releasedAt;
        grace?.Dispose();
        grace = new System.Threading.Timer(_ => FinishGrace(), null, 360, Timeout.Infinite);
    }

    private void FinishGrace()
    {
        lock (gate)
        {
            if (!capturing || handsFree || !pendingStop) return;
            capturing = false; pendingStop = false; grace?.Dispose(); grace = null;
        }
        Stopped?.Invoke();
    }

    private void ResetForSystemTransition()
    {
        lock (gate)
        {
            down.Clear(); suppressedDown.Clear(); grace?.Dispose(); grace = null;
            capturing = false; handsFree = false; pendingStop = false;
        }
        Cancelled?.Invoke();
    }

    private void OnSessionSwitch(object? sender, SessionSwitchEventArgs e) => ResetForSystemTransition();
    private void OnPowerModeChanged(object? sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode is PowerModes.Suspend or PowerModes.Resume) ResetForSystemTransition();
    }

    public void Dispose()
    {
        SystemEvents.SessionSwitch -= OnSessionSwitch; SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        lock (gate) { grace?.Dispose(); grace = null; down.Clear(); suppressedDown.Clear(); }
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }

    private static bool IsModifier(int key) => key is 0xA0 or 0xA1 or 0xA2 or 0xA3 or 0xA4 or 0xA5;
    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)] private struct KbdLlHookStruct { public uint VkCode; public uint ScanCode; public uint Flags; public uint Time; public UIntPtr ExtraInfo; }
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc callback, IntPtr module, uint threadId);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string? name);
}
