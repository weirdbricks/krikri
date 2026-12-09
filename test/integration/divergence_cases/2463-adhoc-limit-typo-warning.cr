describe "divergence corpus" do
  it "replays 2463-adhoc-limit-typo-warning" do
    expected, actual, report = divergence_transcripts(2463, "adhoc-limit-typo-warning")
    assert_equal(expected, actual, report)
  end
end
