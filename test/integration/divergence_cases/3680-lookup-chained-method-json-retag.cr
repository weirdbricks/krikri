describe "divergence corpus" do
  it "replays 3680-lookup-chained-method-json-retag" do
    expected, actual, report = divergence_transcripts(3680, "lookup-chained-method-json-retag")
    assert_equal(expected, actual, report)
  end
end
