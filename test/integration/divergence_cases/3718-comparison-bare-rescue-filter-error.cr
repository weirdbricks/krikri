describe "divergence corpus" do
  it "replays 3718-comparison-bare-rescue-filter-error" do
    expected, actual, report = divergence_transcripts(3718, "comparison-bare-rescue-filter-error")
    assert_equal(expected, actual, report)
  end
end
