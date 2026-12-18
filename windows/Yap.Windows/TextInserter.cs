using System.ComponentModel;
using System.Runtime.InteropServices;

namespace Yap.Windows;

public static class TextInserter
{
    public static async Task PasteAsync(string text, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        string? oldText = null;
        try { if (Clipboard.ContainsText()) oldText = Clipboard.GetText(); } catch { }
        try
        {
            Clipboard.SetText(text);
            var inputs = new[] { KeyInput(0x11, false), KeyInput(0x56, false), KeyInput(0x56, true), KeyInput(0x11, true) };
            var sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
            if (sent != (uint)inputs.Length) throw new Win32Exception(Marshal.GetLastWin32Error(), "Windows rejected the paste input.");
            await Task.Delay(250, cancellationToken);
            // Restore only if the focused app did not replace the clipboard in the meantime.
            if (Clipboard.ContainsText() && Clipboard.GetText() == text && oldText is not null)
                Clipboard.SetText(oldText);
        }
        finally
        {
            if (oldText is not null)
            {
                try
                {
                    if (Clipboard.ContainsText() && Clipboard.GetText() == text) Clipboard.SetText(oldText);
                }
                catch { }
            }
        }
    }

    private static INPUT KeyInput(ushort key, bool up) => new()
    {
        Type = 1,
        U = new InputUnion { Keyboard = new KEYBDINPUT { Vk = key, Scan = 0, Flags = up ? 2u : 0u, Time = 0, Extra = UIntPtr.Zero } },
    };

    [StructLayout(LayoutKind.Sequential)] internal struct INPUT { public uint Type; public InputUnion U; }
    [StructLayout(LayoutKind.Explicit)] internal struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT Mouse;
        [FieldOffset(0)] public KEYBDINPUT Keyboard;
        [FieldOffset(0)] public HARDWAREINPUT Hardware;
    }
    [StructLayout(LayoutKind.Sequential)] internal struct MOUSEINPUT { public int X, Y; public uint MouseData, Flags, Time; public UIntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)] internal struct KEYBDINPUT { public ushort Vk, Scan; public uint Flags, Time; public UIntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)] internal struct HARDWAREINPUT { public uint Msg; public ushort ParamL, ParamH; }
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
}
