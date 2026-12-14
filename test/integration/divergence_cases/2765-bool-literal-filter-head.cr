describe "divergence corpus" do
  it "replays 2765-bool-literal-filter-head" do
    expected, actual, report = divergence_transcripts(2765, "bool-literal-filter-head")
    assert_equal(expected, actual, report)
  end
end
