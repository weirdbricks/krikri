describe "divergence corpus" do
  it "replays 3781-paren-filter-bool-none" do
    expected, actual, report = divergence_transcripts(3781, "paren-filter-bool-none")
    assert_equal(expected, actual, report)
  end
end
