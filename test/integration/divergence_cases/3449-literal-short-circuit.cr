describe "divergence corpus" do
  it "replays 3449-literal-short-circuit" do
    expected, actual, report = divergence_transcripts(3449, "literal-short-circuit")
    assert_equal(expected, actual, report)
  end
end
