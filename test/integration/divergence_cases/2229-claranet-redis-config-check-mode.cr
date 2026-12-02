describe "divergence corpus" do
  it "replays 2229-claranet-redis-config-check-mode" do
    expected, actual, report = divergence_transcripts(2229, "claranet-redis-config-check-mode")
    assert_equal(expected, actual, report)
  end
end
