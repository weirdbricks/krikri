describe "divergence corpus" do
  it "replays 3511-json-query-errors" do
    expected, actual, report = divergence_transcripts(3511, "json-query-errors")
    assert_equal(expected, actual, report)
  end
end
