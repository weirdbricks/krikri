describe "divergence corpus 3795" do
  it "replays 3795-staging-failure-not-ssh" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3795, "staging-failure-not-ssh")
    assert_equal(expected, actual, report)
    # The UNREACHABLE booking exits 4 (the captured exit_code.txt pins it);
    # the transcript alone would not catch a booking that exits 0.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
