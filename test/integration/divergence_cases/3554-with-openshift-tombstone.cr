describe "divergence corpus" do
  it "replays 3554-with-openshift-tombstone" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3554, "with-openshift-tombstone")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
