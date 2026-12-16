describe "divergence corpus" do
  it "replays 2965-literal-braces-beside-deferred-leaf" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2965, "literal-braces-beside-deferred-leaf")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
