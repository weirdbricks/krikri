describe "divergence corpus" do
  it "replays 3563-lookup-load-failure-caused-by" do
    expected, actual, report = divergence_transcripts(3563, "lookup-load-failure-caused-by")
    assert_equal(expected, actual, report)
  end
end
