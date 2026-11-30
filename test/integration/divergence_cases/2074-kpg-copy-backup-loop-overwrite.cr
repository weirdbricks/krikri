describe "divergence corpus" do
  it "replays 2074-kpg-copy-backup-loop-overwrite" do
    expected, actual, report = divergence_transcripts(2074, "kpg-copy-backup-loop-overwrite")
    assert_equal(expected, actual, report)
  end
end
