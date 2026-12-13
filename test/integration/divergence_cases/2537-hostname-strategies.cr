describe "divergence corpus" do
  it "replays 2537-hostname-strategies" do
    expected, actual, report = divergence_transcripts(2537, "hostname-strategies")
    assert_equal(expected, actual, report)
  end
end
