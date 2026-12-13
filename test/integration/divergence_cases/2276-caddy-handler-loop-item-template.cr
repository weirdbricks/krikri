describe "divergence corpus" do
  it "replays 2276-caddy-handler-loop-item-template" do
    expected, actual, report = divergence_transcripts(2276, "caddy-handler-loop-item-template")
    assert_equal(expected, actual, report)
  end
end
