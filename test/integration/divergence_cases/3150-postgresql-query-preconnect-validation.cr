describe "divergence corpus" do
  it "replays 3150-postgresql-query-preconnect-validation" do
    expected, actual, report = divergence_transcripts(3150, "postgresql-query-preconnect-validation")
    assert_equal(expected, actual, report)
  end
end
