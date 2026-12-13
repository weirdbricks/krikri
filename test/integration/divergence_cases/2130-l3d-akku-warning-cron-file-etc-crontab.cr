describe "divergence corpus" do
  it "replays 2130-l3d-akku-warning-cron-file-etc-crontab" do
    expected, actual, report = divergence_transcripts(2130, "l3d-akku-warning-cron-file-etc-crontab")
    assert_equal(expected, actual, report)
  end
end
