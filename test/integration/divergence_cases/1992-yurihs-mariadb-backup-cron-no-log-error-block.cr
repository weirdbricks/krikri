describe "divergence corpus" do
  it "replays 1992-yurihs-mariadb-backup-cron-no-log-error-block" do
    expected, actual, report = divergence_transcripts(1992, "yurihs-mariadb-backup-cron-no-log-error-block")
    assert_equal(expected, actual, report)
  end
end
