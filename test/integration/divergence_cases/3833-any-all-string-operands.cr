describe "divergence corpus" do
  it "replays 3833-any-all-string-operands" do
    expected, actual, report, _expected_rc, _actual_rc = divergence_transcripts_and_exit(3833, "any-all-string-operands")
    assert_equal(expected, actual, report)
  end
end
