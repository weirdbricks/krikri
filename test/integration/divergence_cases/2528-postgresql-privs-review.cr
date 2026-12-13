describe "divergence corpus" do
  it "replays 2528-postgresql-privs-review" do
    expected, actual, report = divergence_transcripts(2528, "postgresql-privs-review")
    assert_equal(expected, actual, report)
  end
end
