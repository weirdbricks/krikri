describe "divergence corpus" do
  it "replays 2513-exphost-download-unnamed-debug-origin" do
    expected, actual, report = divergence_transcripts(2513, "exphost-download-unnamed-debug-origin")
    assert_equal(expected, actual, report)
  end
end
