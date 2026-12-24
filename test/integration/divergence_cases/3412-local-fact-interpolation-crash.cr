describe "divergence corpus" do
  it "replays 3412-local-fact-interpolation-crash" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3412, "local-fact-interpolation-crash")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc)
  end
end
