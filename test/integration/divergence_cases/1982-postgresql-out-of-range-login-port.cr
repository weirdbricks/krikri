describe "divergence corpus" do
  it "replays 1982-postgresql-out-of-range-login-port" do
    expected, actual, report = divergence_transcripts(1982, "postgresql-out-of-range-login-port")
    assert_equal(expected, actual, report)
  end
end
