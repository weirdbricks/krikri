describe "divergence corpus" do
  it "replays 2336-gwerlas-system-empty-loop-var-collision" do
    expected, actual, report = divergence_transcripts(2336, "gwerlas-system-empty-loop-var-collision")
    assert_equal(expected, actual, report)
  end
end
