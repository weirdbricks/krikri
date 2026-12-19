describe "divergence corpus" do
  it "replays 3097-debug-loop-var-underscore-msg" do
    expected, actual, report = divergence_transcripts(3097, "debug-loop-var-underscore-msg")
    assert_equal(expected, actual, report)
  end
end
