describe "divergence corpus" do
  it "replays 3591-section-handler-flush" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3591, "section-handler-flush")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "3591-section-handler-flush exit code")
  end
end
