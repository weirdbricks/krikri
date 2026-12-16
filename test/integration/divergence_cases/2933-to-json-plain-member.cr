describe "divergence corpus" do
  it "replays 2933-to-json-plain-member" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2933, "to-json-plain-member")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
