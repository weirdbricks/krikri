describe "divergence corpus" do
  it "replays 1997-dev-sec-ssh-hardening-create-sshd-config-and-set-permissions-to-root-600" do
    expected, actual, report = divergence_transcripts(1997, "dev-sec-ssh-hardening-create-sshd-config-and-set-permissions-to-root-600")
    assert_equal(expected, actual, report)
  end
end
