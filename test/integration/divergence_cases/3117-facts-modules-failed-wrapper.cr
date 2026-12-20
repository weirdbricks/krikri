describe "divergence corpus" do
  it "replays 3117-facts-modules-failed-wrapper" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3117, "facts-modules-failed-wrapper")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "#{report}\nexit status")
  end
end
