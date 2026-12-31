describe "divergence corpus" do
  it "replays 3852-chain-parser-mandatory-msg" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3852, "chain-parser-mandatory-msg")
    assert_equal(expected, actual, report)
    # The play completes under ignore_errors (real exits 0), so the captured
    # transcript alone pins the behaviour; the rc assertion stays for the
    # day a re-capture finds a nonzero status.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
