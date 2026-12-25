describe "divergence corpus" do
  it "replays 3373-replace-named-group-in-comment" do
    expected, actual, report = divergence_transcripts(3373, "replace-named-group-in-comment")
    assert_equal(expected, actual, report)
  end
end
