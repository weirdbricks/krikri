describe "divergence corpus" do
  it "replays 3945-to-uuid-namespace-cause" do
    expected, actual, report = divergence_transcripts(3945, "to-uuid-namespace-cause")
    assert_equal(expected, actual, report)
  end
end
