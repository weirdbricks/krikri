describe "divergence corpus" do
  it "replays 3229-acikogun-winit-go-string-contains" do
    expected, actual, report = divergence_transcripts(3229, "acikogun-winit-go-string-contains")
    assert_equal(expected, actual, report)
  end
end
