describe "divergence corpus" do
  it "replays 2316-githubixx-harden-linux-restart-ssh" do
    expected, actual, report = divergence_transcripts(2316, "githubixx-harden-linux-restart-ssh")
    assert_equal(expected, actual, report)
  end
end
