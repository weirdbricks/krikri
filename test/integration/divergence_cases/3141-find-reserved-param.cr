describe "divergence corpus" do
  it "replays 3141-find-reserved-param" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3141, "find-reserved-param")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "3141-find-reserved-param exit status")
  end
end
