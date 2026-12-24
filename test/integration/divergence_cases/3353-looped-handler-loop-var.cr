describe "divergence corpus" do
  it "replays 3353-looped-handler-loop-var" do
    expected, actual, report = divergence_transcripts(3353, "looped-handler-loop-var")
    assert_equal(expected, actual, report)
  end
end
