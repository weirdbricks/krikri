describe "divergence corpus" do
  it "replays 2284-buluma-debug-show-vars" do
    expected, actual, report = divergence_transcripts(2284, "buluma-debug-show-vars")
    assert_equal(expected, actual, report)
  end
end
