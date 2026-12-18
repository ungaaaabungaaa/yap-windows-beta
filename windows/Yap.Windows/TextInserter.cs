using System.Runtime.InteropServices;

namespace Yap.Windows;

public static class TextInserter
{
    public static void Paste(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        var old = Clipboard.ContainsText() ? Clipboard.GetText() : null;
        try
        {
            Clipboard.SetText(text);
            Thread.Sleep(35);
            SendKey(0x11, true); SendKey(0x56, true); SendKey(0x56, false); SendKey(0x11, false);
            Thread.Sleep(90);
        }
        finally
        {
            try { if (old is null) Clipboard.Clear(); else Clipboard.SetText(old); } catch { }
        }
    }

    private static void SendKey(ushort key, bool down) => SendInput(1, new[] { new INPUT { Type = 1, U = new InputUnion { Keyboard = new KEYBDINPUT { Vk = key, Flags = down ? 0u : 2u } } } }, Marshal.SizeOf<INPUT>());
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint Type; public InputUnion U; }
    [StructLayout(LayoutKind.Explicit)] private struct InputUnion { [FieldOffset(0)] public KEYBDINPUT Keyboard; }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT { public ushort Vk, Scan, Flags, Time; public UIntPtr Extra; }
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
}
