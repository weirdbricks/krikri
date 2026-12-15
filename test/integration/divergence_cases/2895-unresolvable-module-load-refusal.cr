describe "divergence corpus" do
  it "replays 2895-unresolvable-module-load-refusal" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2895, "unresolvable-module-load-refusal")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "#{report}\nexit status")
  end
end
