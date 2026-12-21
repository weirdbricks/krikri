describe "divergence corpus" do
  it "replays 3153-service-fact-routing" do
    expected, actual, report = divergence_transcripts(3153, "service-fact-routing")
    assert_equal(expected, actual, report)
  end
end
