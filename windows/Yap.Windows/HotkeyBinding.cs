namespace Yap.Windows;

/// Windows low-level hooks report side-specific modifier virtual keys. A binding therefore stores
/// alternatives for generic modifiers such as Ctrl, while keeping Right Alt side-specific.
public sealed class HotkeyBinding
{
    private static readonly Dictionary<string, int[]> KeyGroups = new(StringComparer.OrdinalIgnoreCase)
    {
        ["space"] = new[] { 0x20 }, ["f1"] = new[] { 0x70 }, ["f2"] = new[] { 0x71 }, ["f3"] = new[] { 0x72 }, ["f4"] = new[] { 0x73 },
        ["f5"] = new[] { 0x74 }, ["f6"] = new[] { 0x75 }, ["f7"] = new[] { 0x76 }, ["f8"] = new[] { 0x77 }, ["f9"] = new[] { 0x78 },
        ["f10"] = new[] { 0x79 }, ["f11"] = new[] { 0x7A }, ["f12"] = new[] { 0x7B },
        ["right_alt"] = new[] { 0xA5 }, ["left_alt"] = new[] { 0xA4 }, ["right_control"] = new[] { 0xA3 }, ["left_control"] = new[] { 0xA2 },
        ["right_shift"] = new[] { 0xA1 }, ["left_shift"] = new[] { 0xA0 },
        ["ctrl"] = new[] { 0xA2, 0xA3 }, ["control"] = new[] { 0xA2, 0xA3 },
        ["shift"] = new[] { 0xA0, 0xA1 }, ["alt"] = new[] { 0xA4, 0xA5 }, ["option"] = new[] { 0xA4, 0xA5 },
    };

    public string Text { get; }
    public IReadOnlySet<int> VirtualKeys { get; }
    public IReadOnlyList<IReadOnlySet<int>> Groups { get; }
    public bool IsModifierOnly { get; }
    public int PrimaryKey => VirtualKeys.First();

    private HotkeyBinding(string text, IReadOnlyList<IReadOnlySet<int>> groups, bool modifierOnly)
    {
        Text = text;
        Groups = groups;
        IsModifierOnly = modifierOnly;
        VirtualKeys = groups.SelectMany(x => x).ToHashSet();
    }

    public bool Matches(IReadOnlySet<int> down)
    {
        if (!Groups.All(group => group.Any(down.Contains))) return false;
        var requiredModifierKeys = Groups.SelectMany(group => group).Where(IsModifier).ToHashSet();
        return down.Where(IsModifier).All(key => requiredModifierKeys.Contains(key) ||
            Groups.Any(group => group.Contains(key)));
    }
    public bool Contains(int key) => VirtualKeys.Contains(key);

    public static HotkeyBinding Parse(string value)
    {
        var parts = value.Trim().Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length == 0) throw new FormatException("The hotkey cannot be empty.");
        var groups = new List<IReadOnlySet<int>>();
        var canonical = new List<string>();
        foreach (var raw in parts)
        {
            var token = raw.Trim().ToLowerInvariant().Replace('-', '_').Replace(' ', '_');
            if (!KeyGroups.TryGetValue(token, out var keys))
                throw new FormatException($"Unknown Windows key '{raw}'. Use Right Alt, F9, or Ctrl+Shift+Space.");
            groups.Add(keys.ToHashSet()); canonical.Add(CanonicalToken(token));
        }
        var modifierOnly = groups.All(group => group.All(IsModifier));
        if (modifierOnly && groups.Count > 1)
            throw new FormatException("Use one modifier by itself, or add a non-modifier key.");
        return new HotkeyBinding(string.Join('+', canonical), groups, modifierOnly);
    }

    private static bool IsModifier(int key) => key is 0xA0 or 0xA1 or 0xA2 or 0xA3 or 0xA4 or 0xA5;
    private static string CanonicalToken(string token) => token switch
    {
        "control" => "ctrl", "option" => "alt", _ => token,
    };
}
