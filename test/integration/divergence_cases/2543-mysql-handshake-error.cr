describe "divergence corpus" do
  it "replays 2543-mysql-handshake-error" do
    expected, actual, report = divergence_transcripts(2543, "mysql-handshake-error")
    assert_equal(expected, actual, report)
  end
end
