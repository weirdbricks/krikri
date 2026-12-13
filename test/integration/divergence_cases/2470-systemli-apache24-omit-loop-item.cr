describe "divergence corpus" do
  it "replays 2470-systemli-apache24-omit-loop-item" do
    expected, actual, report = divergence_transcripts(2470, "systemli-apache24-omit-loop-item")
    assert_equal(expected, actual, report)
  end
end
