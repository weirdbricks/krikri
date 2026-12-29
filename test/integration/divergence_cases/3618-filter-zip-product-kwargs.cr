describe "divergence corpus" do
  it "replays 3618-filter-zip-product-kwargs" do
    expected, actual, report = divergence_transcripts(3618, "filter-zip-product-kwargs")
    assert_equal(expected, actual, report)
  end
end
