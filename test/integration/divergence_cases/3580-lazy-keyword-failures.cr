describe "divergence corpus" do
  it "replays 3580-lazy-keyword-failures" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3580, "lazy-keyword-failures")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
