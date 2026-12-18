describe "divergence corpus" do
  it "replays 3009-postgresql-set-collection-deprecation" do
    expected, actual, report = divergence_transcripts(3009, "postgresql-set-collection-deprecation")
    assert_equal(expected, actual, report)
  end
end
