describe "divergence corpus" do
  it "replays 2695-port-ssh-port-alias" do
    expected, actual, report = divergence_transcripts(2695, "port-ssh-port-alias")
    assert_equal(expected, actual, report)
  end
end
