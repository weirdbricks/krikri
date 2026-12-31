describe "divergence corpus" do
  it "replays 3809-rekey-missing-key" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3809, "rekey-missing-key")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
