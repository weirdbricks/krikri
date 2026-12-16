describe "divergence corpus" do
  it "replays 2949-unsafe-conditional-untrusted" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2949, "unsafe-conditional-untrusted")
    assert_equal(expected, actual, report)
    # The trust refusal exits rc 2, which the transcript does not carry.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
