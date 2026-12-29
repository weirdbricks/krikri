describe "divergence corpus" do
  it "replays 3618-native-custom-filter-side-effect" do
    expected, actual, report = divergence_transcripts(3618, "native-custom-filter-side-effect")
    assert_equal(expected, actual, report)
  end
end
