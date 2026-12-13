describe "divergence corpus" do
  it "replays 2137-pescobar-commented-when-item-deprecation" do
    expected, actual, report = divergence_transcripts(2137, "pescobar-commented-when-item-deprecation")
    assert_equal(expected, actual, report)
  end
end
