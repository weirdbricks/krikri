describe "divergence corpus" do
  it "replays 2923-include-role-no-log-included-line" do
    expected, actual, report = divergence_transcripts(2923, "include-role-no-log-included-line")
    assert_equal(expected, actual, report)
  end
end
