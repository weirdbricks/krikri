describe "divergence corpus" do
  it "replays 3860-contains-missing-argument" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3860, "contains-missing-argument")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
