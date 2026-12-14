describe "divergence corpus" do
  it "replays 2756-sequence-backwards-range" do
    expected, actual, report = divergence_transcripts(2756, "sequence-backwards-range")
    assert_equal(expected, actual, report)
  end
end
