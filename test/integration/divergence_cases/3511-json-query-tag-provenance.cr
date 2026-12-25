describe "divergence corpus" do
  it "replays 3511-json-query-tag-provenance" do
    expected, actual, report = divergence_transcripts(3511, "json-query-tag-provenance")
    assert_equal(expected, actual, report)
  end
end
