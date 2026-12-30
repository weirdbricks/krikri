describe "divergence corpus" do
  it "replays 3690-to-uuid-brace-namespace" do
    expected, actual, report = divergence_transcripts(3690, "to-uuid-brace-namespace")
    assert_equal(expected, actual, report)
  end
end
