describe "divergence corpus" do
  it "replays 3048-ssh-remote-shell-executable" do
    expected, actual, report = divergence_transcripts(3048, "ssh-remote-shell-executable")
    assert_equal(expected, actual, report)
  end
end
