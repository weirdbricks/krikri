describe "divergence corpus" do
  it "replays 2554-file-hard-link-and-follow-shapes" do
    expected, actual, report = divergence_transcripts(2554, "file-hard-link-and-follow-shapes")
    assert_equal(expected, actual, report)
  end
end
