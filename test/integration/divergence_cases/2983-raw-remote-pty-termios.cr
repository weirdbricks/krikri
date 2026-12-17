describe "divergence corpus" do
  it "replays 2983-raw-remote-pty-termios" do
    expected, actual, report = divergence_transcripts(2983, "raw-remote-pty-termios")
    assert_equal(expected, actual, report)
  end
end
