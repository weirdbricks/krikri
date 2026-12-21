describe "divergence corpus" do
  it "replays 3151-postgresql-user-trust-input" do
    expected, actual, report = divergence_transcripts(3151, "postgresql-user-trust-input")
    assert_equal(expected, actual, report)
  end
end
