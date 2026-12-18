namespace Yap.Windows.Tests;

public sealed class ModelCatalogTests
{
    [Fact]
    public void RecommendationUsesBaseOnEightGigabyteAvxMachine()
    {
        var system = new SystemSnapshot(8, 8, true, "10", "Mic", true);
        Assert.Equal(YapModel.BaseEnglish, ModelCatalog.Recommend(system).Id);
    }

    [Fact]
    public void SmallModelIsRejectedWithoutRamOrAvx2()
    {
        var model = ModelCatalog.Get(YapModel.SmallEnglish);
        Assert.False(new SystemSnapshot(8, 8, false, "10", "Mic", true).CanRun(model));
    }
}
