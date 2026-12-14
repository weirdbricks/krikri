describe "divergence corpus" do
  it "replays 2757-with-lookup-loop-sources" do
    expected, actual, report = divergence_transcripts(2757, "with-lookup-loop-sources")
    assert_equal(expected, actual, report)
  end
end
