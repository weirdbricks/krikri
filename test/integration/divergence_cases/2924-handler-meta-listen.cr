describe "divergence corpus" do
  it "replays 2924-handler-meta-listen" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2924, "handler-meta-listen")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
