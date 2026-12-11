describe "divergence corpus" do
  it "replays 2647-replace-undecodable-file" do
    expected, actual, report = divergence_transcripts(2647, "replace-undecodable-file")
    assert_equal(expected, actual, report)
  end
end
