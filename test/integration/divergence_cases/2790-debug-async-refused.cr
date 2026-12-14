describe "divergence corpus" do
  it "replays 2790-debug-async-refused" do
    expected, actual, report = divergence_transcripts(2790, "debug-async-refused")
    assert_equal(expected, actual, report)
  end
end
