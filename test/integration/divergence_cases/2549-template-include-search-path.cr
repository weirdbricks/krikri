describe "divergence corpus" do
  it "replays 2549-template-include-search-path" do
    expected, actual, report = divergence_transcripts(2549, "template-include-search-path")
    assert_equal(expected, actual, report)
  end
end
