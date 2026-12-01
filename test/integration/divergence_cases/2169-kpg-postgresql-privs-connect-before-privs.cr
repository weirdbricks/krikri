describe "divergence corpus" do
  it "replays 2169-kpg-postgresql-privs-connect-before-privs" do
    expected, actual, report = divergence_transcripts(2169, "kpg-postgresql-privs-connect-before-privs")
    assert_equal(expected, actual, report)
  end
end
