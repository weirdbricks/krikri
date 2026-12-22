describe "divergence corpus" do
  it "replays 3181-make-remote-tty-stdin" do
    expected, actual, report = divergence_transcripts(3181, "make-remote-tty-stdin")
    assert_equal(expected, actual, report)
  end
end
