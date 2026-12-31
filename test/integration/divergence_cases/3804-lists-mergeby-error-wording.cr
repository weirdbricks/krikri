describe "divergence corpus" do
  it "replays 3804-lists-mergeby-error-wording" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3804, "lists-mergeby-error-wording")
    assert_equal(expected, actual, report)
    # The failing task's process status is part of the recorded behaviour
    # (real ansible exits 2 on a failed task); the captured exit_code.txt
    # pins it alongside the transcript.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
