describe "divergence corpus" do
  it "replays 2870-comment-list-operand" do
    expected, actual, report = divergence_transcripts(2870, "comment-list-operand")
    assert_equal(expected, actual, report)
  end
end
