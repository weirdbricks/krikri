describe "divergence corpus" do
  it "replays 3618-filter-ternary-none-val" do
    expected, actual, report = divergence_transcripts(3618, "filter-ternary-none-val")
    assert_equal(expected, actual, report)
  end
end
