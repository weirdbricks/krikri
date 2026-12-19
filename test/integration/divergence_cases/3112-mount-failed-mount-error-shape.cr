describe "divergence corpus" do
  it "replays 3112-mount-failed-mount-error-shape" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3112, "mount-failed-mount-error-shape")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "#{report}\nexit status")
  end
end
