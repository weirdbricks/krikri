describe "divergence corpus" do
  it "replays 2967-unsafe-conditional-indirection" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2967, "unsafe-conditional-indirection")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
