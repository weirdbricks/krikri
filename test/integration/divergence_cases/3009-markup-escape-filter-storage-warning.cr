describe "divergence corpus" do
  it "replays 3009-markup-escape-filter-storage-warning" do
    expected, actual, report = divergence_transcripts(3009, "markup-escape-filter-storage-warning")
    assert_equal(expected, actual, report)
  end
end
