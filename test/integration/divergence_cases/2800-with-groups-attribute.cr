describe "divergence corpus" do
  it "replays 2800-with-groups-attribute" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2800, "with-groups-attribute")
    assert_equal(expected, actual, report)
    # The bug was a run-time task failure (rc=2, recap present) where real
    # refuses the whole playbook at load time (rc=4, no PLAY output); the
    # transcript differs either way, and the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
