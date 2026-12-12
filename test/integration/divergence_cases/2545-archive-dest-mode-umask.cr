describe "divergence corpus" do
  it "replays 2545-archive-dest-mode-umask" do
    expected, actual, report = divergence_transcripts(2545, "archive-dest-mode-umask")
    assert_equal(expected, actual, report)
  end
end
