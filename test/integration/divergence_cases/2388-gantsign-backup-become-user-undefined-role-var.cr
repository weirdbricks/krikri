describe "divergence corpus" do
  it "replays 2388-gantsign-backup-become-user-undefined-role-var" do
    expected, actual, report = divergence_transcripts(2388, "gantsign-backup-become-user-undefined-role-var")
    assert_equal(expected, actual, report)
  end
end
