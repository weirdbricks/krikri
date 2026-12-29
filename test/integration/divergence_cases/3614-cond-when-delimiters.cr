describe "divergence corpus" do
  it "replays 3614-cond-when-delimiters" do
    expected, actual, report = divergence_transcripts(3614, "cond-when-delimiters")
    assert_equal(expected, actual, report)
  end
end
