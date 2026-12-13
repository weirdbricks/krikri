describe "divergence corpus" do
  it "replays 2287-buluma-debug-device-facts" do
    expected, actual, report = divergence_transcripts(2287, "buluma-debug-device-facts")
    assert_equal(expected, actual, report)
  end
end
