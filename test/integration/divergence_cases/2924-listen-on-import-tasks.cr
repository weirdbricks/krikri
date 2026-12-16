describe "divergence corpus" do
  it "replays 2924-listen-on-import-tasks" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2924, "listen-on-import-tasks")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
