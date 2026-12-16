describe "divergence corpus" do
  it "replays 2947-implicit-gather-become" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2947, "implicit-gather-become")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
