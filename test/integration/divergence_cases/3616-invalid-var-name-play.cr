describe "divergence corpus" do
  it "replays 3616-invalid-var-name-play" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3616, "invalid-var-name-play")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
