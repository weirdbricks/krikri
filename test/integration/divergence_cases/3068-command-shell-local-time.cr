describe "divergence corpus" do
  it "replays 3068-command-shell-local-time" do
    expected, actual, report = divergence_transcripts(3068, "command-shell-local-time")
    assert_equal(expected, actual, report)
  end
end
