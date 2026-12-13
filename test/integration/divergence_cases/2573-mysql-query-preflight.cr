describe "divergence corpus" do
  it "replays 2573-mysql-query-preflight" do
    expected, actual, report = divergence_transcripts(2573, "mysql-query-preflight")
    assert_equal(expected, actual, report)
  end
end
