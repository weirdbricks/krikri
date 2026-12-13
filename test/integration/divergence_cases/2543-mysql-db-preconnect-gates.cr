describe "divergence corpus" do
  it "replays 2543-mysql-db-preconnect-gates" do
    expected, actual, report = divergence_transcripts(2543, "mysql-db-preconnect-gates")
    assert_equal(expected, actual, report)
  end
end
