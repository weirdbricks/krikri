describe "divergence corpus" do
  it "replays 3843-engine-literal-nul-key" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3843, "engine-literal-nul-key")
    assert_equal(expected, actual, report)
    # The play succeeds (rc 0); the recorded behaviour is the transcript.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
