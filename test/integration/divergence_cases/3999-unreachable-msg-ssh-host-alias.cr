describe "divergence corpus" do
  it "replays 3999-unreachable-msg-ssh-host-alias" do
    expected, actual, report = divergence_transcripts(3999, "unreachable-msg-ssh-host-alias")
    assert_equal(expected, actual, report)
  end
end
