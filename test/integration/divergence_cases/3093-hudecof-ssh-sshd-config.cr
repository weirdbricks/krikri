describe "divergence corpus" do
  it "replays 3093-hudecof-ssh-sshd-config" do
    expected, actual, report = divergence_transcripts(3093, "hudecof-ssh-sshd-config")
    assert_equal(expected, actual, report)
  end
end
