describe "divergence corpus" do
  it "replays 2814-sequence-filtered-term-type" do
    expected, actual, report = divergence_transcripts(2814, "sequence-filtered-term-type")
    assert_equal(expected, actual, report)
  end
end
