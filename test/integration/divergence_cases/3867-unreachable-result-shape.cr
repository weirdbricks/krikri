describe "divergence corpus 3867 unreachable result shape" do
  it "replays 3867-unreachable-result-shape" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3867, "unreachable-result-shape")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
