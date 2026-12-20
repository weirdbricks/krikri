describe "divergence corpus" do
  it "replays 3117-facts-modules-skipped-wrapper" do
    expected, actual, report = divergence_transcripts(3117, "facts-modules-skipped-wrapper")
    assert_equal(expected, actual, report)
  end
end
