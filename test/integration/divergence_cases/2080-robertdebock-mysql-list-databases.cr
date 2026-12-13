describe "divergence corpus" do
  it "replays 2080-robertdebock-mysql-list-databases" do
    expected, actual, report = divergence_transcripts(2080, "robertdebock-mysql-list-databases")
    assert_equal(expected, actual, report)
  end
end
