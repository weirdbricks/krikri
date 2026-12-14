describe "divergence corpus" do
  it "replays 2745-string-filters-bool-text" do
    expected, actual, report = divergence_transcripts(2745, "string-filters-bool-text")
    assert_equal(expected, actual, report)
  end
end
