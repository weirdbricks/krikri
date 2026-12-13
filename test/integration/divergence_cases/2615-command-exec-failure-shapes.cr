describe "divergence corpus" do
  it "replays 2615-command-exec-failure-shapes" do
    expected, actual, report = divergence_transcripts(2615, "command-exec-failure-shapes")
    assert_equal(expected, actual, report)
  end
end
