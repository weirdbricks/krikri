describe "divergence corpus" do
  it "replays 3918-empty-delimiter-string" do
    expected, actual, report = divergence_transcripts(3918, "empty-delimiter-string")
    assert_equal(expected, actual, report)
  end
end
