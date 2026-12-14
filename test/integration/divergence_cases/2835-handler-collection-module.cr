describe "divergence corpus" do
  it "replays 2835-handler-collection-module" do
    expected, actual, report = divergence_transcripts(2835, "handler-collection-module")
    assert_equal(expected, actual, report)
  end
end
