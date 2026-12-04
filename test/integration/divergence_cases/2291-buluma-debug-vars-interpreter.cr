describe "divergence corpus" do
  it "replays 2291-buluma-debug-vars-interpreter" do
    expected, actual, report = divergence_transcripts(2291, "buluma-debug-vars-interpreter")
    assert_equal(expected, actual, report)
  end
end
