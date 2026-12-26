describe "divergence corpus" do
  it "replays 3589-handler-once-and-include-grouping" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3589, "handler-once-and-include-grouping")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "3589-handler-once-and-include-grouping exit code")
  end
end
