describe "divergence corpus" do
  it "replays 2625-get-url-backup-file" do
    expected, actual, report = divergence_transcripts(2625, "get-url-backup-file")
    assert_equal(expected, actual, report)
  end
end
