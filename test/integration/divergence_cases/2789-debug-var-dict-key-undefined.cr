describe "divergence corpus" do
  it "replays 2789-debug-var-dict-key-undefined" do
    expected, actual, report = divergence_transcripts(2789, "debug-var-dict-key-undefined")
    assert_equal(expected, actual, report)
  end
end
