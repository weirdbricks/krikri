describe "divergence corpus" do
  it "replays 2575-mysql-user-password-expire-interval" do
    expected, actual, report = divergence_transcripts(2575, "mysql-user-password-expire-interval")
    assert_equal(expected, actual, report)
  end
end
