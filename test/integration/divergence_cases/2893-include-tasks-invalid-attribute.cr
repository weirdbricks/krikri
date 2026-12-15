describe "divergence corpus" do
  it "replays 2893-include-tasks-invalid-attribute" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2893, "include-tasks-invalid-attribute")
    assert_equal(expected, actual, report)
    # A load refusal can differ in process status alone (rc=1 vs 4), which
    # the transcript does not carry; the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
