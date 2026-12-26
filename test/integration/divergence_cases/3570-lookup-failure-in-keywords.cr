describe "divergence corpus" do
  it "replays 3570-lookup-failure-in-keywords" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3570, "lookup-failure-in-keywords")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
