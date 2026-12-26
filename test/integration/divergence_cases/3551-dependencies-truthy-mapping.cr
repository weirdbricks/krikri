describe "divergence corpus" do
  it "replays 3551-dependencies-truthy-mapping" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3551, "dependencies-truthy-mapping")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
