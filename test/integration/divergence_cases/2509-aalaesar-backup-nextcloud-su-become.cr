describe "divergence corpus" do
  it "replays 2509-aalaesar-backup-nextcloud-su-become" do
    expected, actual, report = divergence_transcripts(2509, "aalaesar-backup-nextcloud-su-become")
    assert_equal(expected, actual, report)
  end
end
