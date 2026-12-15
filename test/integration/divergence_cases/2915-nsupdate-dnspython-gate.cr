describe "divergence corpus" do
  it "replays 2915-nsupdate-dnspython-gate" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2915, "nsupdate-dnspython-gate")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
