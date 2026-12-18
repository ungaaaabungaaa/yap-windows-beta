using Xunit;

namespace Yap.Windows.Tests;

public sealed class HotkeyBindingTests
{
    [Fact]
    public void RightAltIsTheDefaultWindowsModifier()
    {
        var binding = HotkeyBinding.Parse("right_alt");
        Assert.True(binding.IsModifierOnly);
        Assert.Contains(0xA5, binding.VirtualKeys);
    }

    [Theory]
    [InlineData("f9")]
    [InlineData("ctrl+shift+space")]
    [InlineData("right_alt")]
    public void SupportedBindingsParse(string value) => Assert.NotEmpty(HotkeyBinding.Parse(value).VirtualKeys);

    [Fact]
    public void HumanReadableModifierNamesRoundTrip()
    {
        var binding = HotkeyBinding.Parse("Ctrl+Shift+Space");
        Assert.Equal("ctrl+shift+space", binding.Text);
        Assert.True(binding.Matches(new HashSet<int> { 0xA3, 0xA0, 0x20 }));
        Assert.Equal("right_alt", HotkeyBinding.Parse("Right Alt").Text);
    }

    [Fact]
    public void UnknownKeysGiveActionableError()
    {
        var error = Assert.Throws<FormatException>(() => HotkeyBinding.Parse("fn"));
        Assert.Contains("Windows key", error.Message);
    }
}
