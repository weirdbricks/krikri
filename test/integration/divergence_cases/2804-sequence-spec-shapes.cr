describe "divergence corpus" do
  it "replays 2804-sequence-spec-shapes" do
    expected, actual, report = divergence_transcripts(2804, "sequence-spec-shapes")
    assert_equal(expected, actual, report)
  end
end
