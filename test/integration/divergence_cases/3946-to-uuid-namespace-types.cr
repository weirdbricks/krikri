describe "divergence corpus" do
  it "replays 3946-to-uuid-namespace-types" do
    expected, actual, report = divergence_transcripts(3946, "to-uuid-namespace-types")
    assert_equal(expected, actual, report)
  end
end
