describe "divergence corpus" do
  it "replays 2782-free-form-import-playbook-task" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2782, "free-form-import-playbook-task")
    assert_equal(expected, actual, report)
    # A task failure's exit status is part of its behaviour (rc=2, not a
    # load refusal's 4); the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
