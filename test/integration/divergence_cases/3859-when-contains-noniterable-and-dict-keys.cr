describe "divergence corpus" do
  it "replays 3859-when-contains-noniterable-and-dict-keys" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3859, "when-contains-noniterable-and-dict-keys")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
