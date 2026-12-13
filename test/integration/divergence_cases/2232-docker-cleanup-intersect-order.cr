describe "divergence corpus" do
  it "replays 2232-docker-cleanup-intersect-order" do
    expected, actual, report = divergence_transcripts(2232, "docker-cleanup-intersect-order")
    assert_equal(expected, actual, report)
  end
end
