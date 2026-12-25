describe "divergence corpus" do
  it "replays 3517-csvfile-split-search-keys" do
    expected, actual, report = divergence_transcripts(3517, "csvfile-split-search-keys")
    assert_equal(expected, actual, report)
  end
end
