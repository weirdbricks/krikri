describe "divergence corpus" do
  it "replays 3853-from-json-raw-invalid-utf8" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3853, "from-json-raw-invalid-utf8")
    assert_equal(expected, actual, report)
    # The refusal fails the task (real exits 2), so the process status is
    # part of the recorded behaviour.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
