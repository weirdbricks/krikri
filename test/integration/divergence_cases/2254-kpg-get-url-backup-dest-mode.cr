describe "divergence corpus" do
  it "replays 2254-kpg-get-url-backup-dest-mode" do
    expected, actual, report = divergence_transcripts(2254, "kpg-get-url-backup-dest-mode")
    assert_equal(expected, actual, report)
  end
end
