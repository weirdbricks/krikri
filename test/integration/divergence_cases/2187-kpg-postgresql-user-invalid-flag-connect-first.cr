describe "divergence corpus" do
  it "replays 2187-kpg-postgresql-user-invalid-flag-connect-first" do
    expected, actual, report = divergence_transcripts(2187, "kpg-postgresql-user-invalid-flag-connect-first")
    assert_equal(expected, actual, report)
  end
end
