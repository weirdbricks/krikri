describe "divergence corpus" do
  it "replays 3618-filter-setops-arity" do
    expected, actual, report = divergence_transcripts(3618, "filter-setops-arity")
    assert_equal(expected, actual, report)
  end
end
