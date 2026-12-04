describe "divergence corpus" do
  it "replays 2320-githubixx-harden-linux-sshd-port-fact" do
    expected, actual, report = divergence_transcripts(2320, "githubixx-harden-linux-sshd-port-fact")
    assert_equal(expected, actual, report)
  end
end
