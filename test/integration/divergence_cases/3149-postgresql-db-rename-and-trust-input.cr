describe "divergence corpus" do
  it "replays 3149-postgresql-db-rename-and-trust-input" do
    expected, actual, report = divergence_transcripts(3149, "postgresql-db-rename-and-trust-input")
    assert_equal(expected, actual, report)
  end
end
