describe "divergence corpus" do
  it "replays 2290-buluma-debug-vars-connection" do
    expected, actual, report = divergence_transcripts(2290, "buluma-debug-vars-connection")
    assert_equal(expected, actual, report)
  end
end
