describe "divergence corpus" do
  it "replays 3729-dpkg-divert-unicode-cmd-quoting" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3729, "dpkg-divert-unicode-cmd-quoting")
    assert_equal(expected, actual, report)
    # The dpkg-divert probe fails (rc=2) on the non-absolute Unicode path;
    # the captured exit_code.txt pins the status beside the transcript.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
