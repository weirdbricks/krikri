describe "divergence corpus" do
  it "replays 2350-mariadb-galera-first-node-when-clause-label" do
    expected, actual, report = divergence_transcripts(2350, "mariadb-galera-first-node-when-clause-label")
    assert_equal(expected, actual, report)
  end
end
