describe "divergence corpus" do
  it "replays 3816-comment-filter-extra-args" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3816, "comment-filter-extra-args")
    assert_equal(expected, actual, report)
    # The refusal is a task-failure templating error, so the run exits
    # nonzero; the captured exit_code.txt pins that status too.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
