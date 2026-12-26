describe "divergence corpus" do
  it "replays 3548-missing-collection-lookup" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3548, "missing-collection-lookup")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
