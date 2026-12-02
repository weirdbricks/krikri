describe "divergence corpus" do
  it "replays 2202-rheinwerk-update-sshd-config-validating-arguments-against-arg-spec-main-configure-sshd-wi" do
    expected, actual, report = divergence_transcripts(2202, "rheinwerk-update-sshd-config-validating-arguments-against-arg-spec-main-configure-sshd-wi")
    assert_equal(expected, actual, report)
  end
end
