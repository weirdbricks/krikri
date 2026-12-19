describe "divergence corpus" do
  it "replays 3106-unarchive-result-files" do
    expected, actual, report = divergence_transcripts(3106, "unarchive-result-files")
    assert_equal(expected, actual, report)
  end
end
