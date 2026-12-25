describe "divergence corpus" do
  it "replays 3460-range-tagged-float" do
    expected, actual, report = divergence_transcripts(3460, "range-tagged-float")
    assert_equal(expected, actual, report)
  end
end
