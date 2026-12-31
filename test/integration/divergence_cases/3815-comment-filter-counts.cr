describe "divergence corpus" do
  it "replays 3815-comment-filter-counts" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3815, "comment-filter-counts")
    assert_equal(expected, actual, report)
    # The invalid-count task fails during argument templating, so the run
    # exits nonzero; the captured exit_code.txt pins that status too.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
