describe "divergence corpus" do
  it "replays 3511-json-query-syntax-errors" do
    expected, actual, report = divergence_transcripts(3511, "json-query-syntax-errors")
    assert_equal(expected, actual, report)
  end
end
