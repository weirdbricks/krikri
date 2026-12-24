describe "divergence corpus" do
  it "replays 3293-pipe-lookup-re-evaluated" do
    expected, actual, report = divergence_transcripts(3293, "pipe-lookup-re-evaluated")
    assert_equal(expected, actual, report)
  end
end
