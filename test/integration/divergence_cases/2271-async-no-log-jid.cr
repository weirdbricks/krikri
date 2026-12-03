describe "divergence corpus" do
  it "replays 2271-async-no-log-jid" do
    expected, actual, report = divergence_transcripts(2271, "async-no-log-jid")
    assert_equal(expected, actual, report)
  end
end
