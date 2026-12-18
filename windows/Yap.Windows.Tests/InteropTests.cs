using System.Runtime.InteropServices;
using Xunit;

namespace Yap.Windows.Tests;

public sealed class InteropTests
{
    [Fact]
    public void InputAbiUsesWindowsSize()
    {
        Assert.Equal(IntPtr.Size == 8 ? 40 : 28, Marshal.SizeOf<Yap.Windows.TextInserter.INPUT>());
        Assert.Equal(IntPtr.Size == 8 ? 24 : 16, Marshal.SizeOf<Yap.Windows.TextInserter.KEYBDINPUT>());
    }
}
