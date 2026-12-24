describe "divergence corpus" do
  it "replays 3504-comment-text-not-pattern" do
    expected, actual, report = divergence_transcripts(3504, "comment-text-not-pattern")
    assert_equal(expected, actual, report)
  end
end
