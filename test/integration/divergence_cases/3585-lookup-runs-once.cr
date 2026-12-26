describe "divergence corpus" do
  it "replays 3585-lookup-runs-once" do
    expected, actual, report = divergence_transcripts(3585, "lookup-runs-once")
    assert_equal(expected, actual, report)
  end
end
