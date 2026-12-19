describe "divergence corpus" do
  it "replays 3054-raw-login-shell-command" do
    expected, actual, report = divergence_transcripts(3054, "raw-login-shell-command")
    assert_equal(expected, actual, report)
  end
end
