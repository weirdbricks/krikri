describe "divergence corpus" do
  it "replays 3883-map-empty-arg-order" do
    expected, actual, report = divergence_transcripts(3883, "map-empty-arg-order")
    assert_equal(expected, actual, report)
  end
end
