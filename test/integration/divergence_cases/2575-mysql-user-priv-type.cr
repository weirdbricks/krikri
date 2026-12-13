describe "divergence corpus" do
  it "replays 2575-mysql-user-priv-type" do
    expected, actual, report = divergence_transcripts(2575, "mysql-user-priv-type")
    assert_equal(expected, actual, report)
  end
end
