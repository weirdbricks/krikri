describe "divergence corpus" do
  it "replays 2795-raw-bootstrap-no-module" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2795, "raw-bootstrap-no-module")
    assert_equal(expected, actual, report)
    # The task's failure status is part of its behaviour; the transcript
    # alone would not catch a run that printed the right text and exited 0.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
