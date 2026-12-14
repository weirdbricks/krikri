describe "divergence corpus" do
  it "replays 2839-invalid-role-definition" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2839, "invalid-role-definition")
    assert_equal(expected, actual, report)
    # Real refuses the run with parser-error rc=4, which the transcript
    # does not carry; the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
