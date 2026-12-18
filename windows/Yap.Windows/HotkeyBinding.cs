namespace Yap.Windows;

public sealed class HotkeyBinding
{
    private static readonly Dictionary<string, int> Keys = new(StringComparer.OrdinalIgnoreCase)
    {
        ["space"] = 0x20, ["f9"] = 0x78, ["f10"] = 0x79, ["f11"] = 0x7A, ["f12"] = 0x7B,
        ["right_alt"] = 0xA5, ["left_alt"] = 0xA4, ["right_control"] = 0xA3, ["left_control"] = 0xA2,
        ["right_shift"] = 0xA1, ["left_shift"] = 0xA0,
    };

    public string Text { get; }
    public IReadOnlySet<int> VirtualKeys { get; }
    public bool IsModifierOnly { get; }
    public int PrimaryKey => VirtualKeys.First();

    private HotkeyBinding(string text, IReadOnlySet<int> keys, bool modifierOnly)
    {
        Text = text;
        VirtualKeys = keys;
        IsModifierOnly = modifierOnly;
    }

    public static HotkeyBinding Parse(string value)
    {
        var parts = value.Trim().Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length == 0) throw new FormatException("The hotkey cannot be empty.");
        var keys = new HashSet<int>();
        foreach (var part in parts)
        {
            if (Keys.TryGetValue(part, out var key)) keys.Add(key);
            else if (part.Length == 1 && char.IsLetterOrDigit(part[0])) keys.Add(char.ToUpperInvariant(part[0]));
            else throw new FormatException($"Unknown Windows key '{part}'. Use Right Alt, F9, or Ctrl+Shift+Space.");
        }
        var modifierOnly = keys.All(IsModifier);
        if (modifierOnly && keys.Count > 1)
            throw new FormatException("Use one modifier by itself, or add a non-modifier key.");
        return new HotkeyBinding(string.Join('+', parts.Select(Canonical)), keys, modifierOnly);
    }

    private static bool IsModifier(int key) => key is 0xA0 or 0xA1 or 0xA2 or 0xA3 or 0xA4 or 0xA5;
    private static string Canonical(string value) => value.Equals("right_alt", StringComparison.OrdinalIgnoreCase) ? "Right Alt" :
        value.Equals("left_alt", StringComparison.OrdinalIgnoreCase) ? "Left Alt" : value.ToUpperInvariant();
}
