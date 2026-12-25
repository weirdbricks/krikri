describe "divergence corpus" do
  it "replays 3511-json-query-value-edges" do
    expected, actual, report = divergence_transcripts(3511, "json-query-value-edges")
    assert_equal(expected, actual, report)
  end
end
