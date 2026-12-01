describe "divergence corpus" do
  it "replays 2129-buluma-postgres-initialize-database" do
    expected, actual, report = divergence_transcripts(2129, "buluma-postgres-initialize-database")
    assert_equal(expected, actual, report)
  end
end
