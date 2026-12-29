describe "divergence corpus" do
  it "replays 3618-wire-rawparams-debug" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3618, "wire-rawparams-debug")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc, "#{report}\nexit status")
  end
end
