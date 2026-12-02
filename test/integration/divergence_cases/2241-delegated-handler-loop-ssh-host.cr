describe "divergence corpus" do
  it "replays 2241-delegated-handler-loop-ssh-host" do
    expected, actual, report = divergence_transcripts(2241, "delegated-handler-loop-ssh-host")
    assert_equal(expected, actual, report)
  end
end
