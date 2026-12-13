describe "divergence corpus" do
  it "replays 2178-vihuhool-postgresql-bool-fact-deprecation" do
    expected, actual, report = divergence_transcripts(2178, "vihuhool-postgresql-bool-fact-deprecation")
    assert_equal(expected, actual, report)
  end
end
