describe "divergence corpus" do
  it "replays 3618-lookup-first-found-split" do
    expected, actual, report = divergence_transcripts(3618, "lookup-first-found-split")
    assert_equal(expected, actual, report)
  end
end
