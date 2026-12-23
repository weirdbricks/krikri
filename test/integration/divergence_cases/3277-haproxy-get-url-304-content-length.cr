describe "divergence corpus" do
  it "replays 3277-haproxy-get-url-304-content-length" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3277, "haproxy-get-url-304-content-length")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
