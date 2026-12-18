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
    public void UnknownKeysGiveActionableError()
    {
        var error = Assert.Throws<FormatException>(() => HotkeyBinding.Parse("fn"));
        Assert.Contains("Windows key", error.Message);
    }
}
