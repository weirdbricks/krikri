describe "divergence corpus" do
  it "replays 3444-vars-files-nondict" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3444, "vars-files-nondict")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
