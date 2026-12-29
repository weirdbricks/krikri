describe "divergence corpus" do
  it "replays 3630-lookup-first-found-query-split" do
    expected, actual, report = divergence_transcripts(3630, "lookup-first-found-query-split")
    assert_equal(expected, actual, report)
  end
end
