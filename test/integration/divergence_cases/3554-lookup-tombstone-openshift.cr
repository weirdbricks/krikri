describe "divergence corpus" do
  it "replays 3554-lookup-tombstone-openshift" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3554, "lookup-tombstone-openshift")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
