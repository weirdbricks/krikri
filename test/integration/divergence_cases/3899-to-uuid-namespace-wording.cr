describe "divergence corpus" do
  it "replays 3899-to-uuid-namespace-wording" do
    expected, actual, report = divergence_transcripts(3899, "to-uuid-namespace-wording")
    assert_equal(expected, actual, report)
  end
end
