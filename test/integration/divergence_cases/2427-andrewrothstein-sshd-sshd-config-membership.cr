describe "divergence corpus" do
  it "replays 2427-andrewrothstein-sshd-sshd-config-membership" do
    expected, actual, report = divergence_transcripts(2427, "andrewrothstein-sshd-sshd-config-membership")
    assert_equal(expected, actual, report)
  end
end
