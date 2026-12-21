describe "divergence corpus" do
  it "replays 3142-group-reserved-param" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3142, "group-reserved-param")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "3142-group-reserved-param exit status")
  end
end
