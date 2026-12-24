describe "divergence corpus" do
  it "replays 3480-static-import-undefined" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3480, "static-import-undefined")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
