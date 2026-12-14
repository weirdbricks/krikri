describe "divergence corpus" do
  it "replays 2768-attr-filter-getattr" do
    expected, actual, report = divergence_transcripts(2768, "attr-filter-getattr")
    assert_equal(expected, actual, report)
  end
end
