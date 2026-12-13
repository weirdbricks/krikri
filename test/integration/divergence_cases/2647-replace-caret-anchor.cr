describe "divergence corpus" do
  it "replays 2647-replace-caret-anchor" do
    expected, actual, report = divergence_transcripts(2647, "replace-caret-anchor")
    assert_equal(expected, actual, report)
  end
end
