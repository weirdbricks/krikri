describe "divergence corpus" do
  it "replays 3511-json-query-from-json" do
    expected, actual, report = divergence_transcripts(3511, "json-query-from-json")
    assert_equal(expected, actual, report)
  end
end
