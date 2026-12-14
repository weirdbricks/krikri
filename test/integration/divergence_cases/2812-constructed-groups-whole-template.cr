describe "divergence corpus" do
  it "replays 2812-constructed-groups-whole-template" do
    expected, actual, report = divergence_transcripts(2812, "constructed-groups-whole-template")
    assert_equal(expected, actual, report)
  end
end
