describe "divergence corpus" do
  it "replays 2964-unsafe-text-literal-promotion" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2964, "unsafe-text-literal-promotion")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
