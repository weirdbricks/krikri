describe "divergence corpus" do
  it "replays 2966-stringify-deferred-member" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2966, "stringify-deferred-member")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
