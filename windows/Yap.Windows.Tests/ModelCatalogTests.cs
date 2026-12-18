using Xunit;

namespace Yap.Windows.Tests;

public sealed class ModelCatalogTests
{
    [Fact]
    public void RecommendationUsesBaseOnEightGigabyteAvxMachine()
    {
        var system = new SystemSnapshot(8, 8, true, "10", "Mic", true, true);
        Assert.Equal(YapModel.BaseEnglish, ModelCatalog.Recommend(system).Id);
    }

    [Fact]
    public void SmallModelIsRejectedWhenRamIsLow()
    {
        var model = ModelCatalog.Get(YapModel.SmallEnglish);
        Assert.False(new SystemSnapshot(8, 8, false, "10", "Mic", true, true).CanRun(model));
    }
}
