describe "divergence corpus" do
  it "replays 2837-role-not-found-quoting" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2837, "role-not-found-quoting")
    assert_equal(expected, actual, report)
    # The refusal's process status is part of its behaviour, and the
    # transcript cannot carry it; the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
