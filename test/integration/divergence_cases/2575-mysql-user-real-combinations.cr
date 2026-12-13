describe "divergence corpus" do
  it "replays 2575-mysql-user-real-combinations" do
    expected, actual, report = divergence_transcripts(2575, "mysql-user-real-combinations")
    assert_equal(expected, actual, report)
  end
end
