describe "divergence corpus" do
  it "replays 2481-systemli-apache24-arg-spec-list-fact-deprecation" do
    expected, actual, report = divergence_transcripts(2481, "systemli-apache24-arg-spec-list-fact-deprecation")
    assert_equal(expected, actual, report)
  end
end
