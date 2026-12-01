describe "divergence corpus" do
  it "replays 2162-andrewrothstein-pkg-upgrade-defined-value-deprecation" do
    expected, actual, report = divergence_transcripts(2162, "andrewrothstein-pkg-upgrade-defined-value-deprecation")
    assert_equal(expected, actual, report)
  end
end
