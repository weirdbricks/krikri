describe "divergence corpus" do
  it "replays 2816-collection-default-scope" do
    expected, actual, report = divergence_transcripts(2816, "collection-default-scope")
    assert_equal(expected, actual, report)
  end
end
