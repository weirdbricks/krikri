describe "divergence corpus" do
  it "replays 2104-macos-command-module-exec-format" do
    expected, actual, report = divergence_transcripts(2104, "macos-command-module-exec-format")
    assert_equal(expected, actual, report)
  end
end
