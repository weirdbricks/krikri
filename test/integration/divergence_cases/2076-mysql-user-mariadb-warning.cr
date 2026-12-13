describe "divergence corpus" do
  it "replays 2076-mysql-user-mariadb-warning" do
    expected, actual, report = divergence_transcripts(2076, "mysql-user-mariadb-warning")
    assert_equal(expected, actual, report)
  end
end
