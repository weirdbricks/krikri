describe "divergence corpus" do
  it "replays 3131-unscoped-bare-module-refusal" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3131, "unscoped-bare-module-refusal")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "#{report}\nexit status")
  end
end
