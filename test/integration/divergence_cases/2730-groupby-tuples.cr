describe "divergence corpus" do
  it "replays 2730-groupby-tuples" do
    expected, actual, report = divergence_transcripts(2730, "groupby-tuples")
    assert_equal(expected, actual, report)
  end
end
