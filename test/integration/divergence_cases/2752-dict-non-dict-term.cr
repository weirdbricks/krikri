describe "divergence corpus" do
  it "replays 2752-dict-non-dict-term" do
    expected, actual, report = divergence_transcripts(2752, "dict-non-dict-term")
    assert_equal(expected, actual, report)
  end
end
