describe "divergence corpus" do
  it "replays 2787-debug-var-json-text-string" do
    expected, actual, report = divergence_transcripts(2787, "debug-var-json-text-string")
    assert_equal(expected, actual, report)
  end
end
