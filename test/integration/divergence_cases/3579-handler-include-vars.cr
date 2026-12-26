describe "divergence corpus" do
  it "replays 3579-handler-include-vars" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3579, "handler-include-vars")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
