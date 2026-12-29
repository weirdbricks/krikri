describe "divergence corpus" do
  it "replays 3671-product-repeat-ignored" do
    expected, actual, report = divergence_transcripts(3671, "product-repeat-ignored")
    assert_equal(expected, actual, report)
  end
end
