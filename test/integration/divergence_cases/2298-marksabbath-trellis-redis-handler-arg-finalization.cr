describe "divergence corpus" do
  it "replays 2298-marksabbath-trellis-redis-handler-arg-finalization" do
    expected, actual, report = divergence_transcripts(2298, "marksabbath-trellis-redis-handler-arg-finalization")
    assert_equal(expected, actual, report)
  end
end
