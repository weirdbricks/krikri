describe "divergence corpus" do
  it "replays 2632-pam-limits-backup-and-dest-shape" do
    expected, actual, report = divergence_transcripts(2632, "pam-limits-backup-and-dest-shape")
    assert_equal(expected, actual, report)
  end
end
