describe "divergence corpus" do
  it "replays 2821-collection-action-plugin" do
    expected, actual, report = divergence_transcripts(2821, "collection-action-plugin")
    assert_equal(expected, actual, report)
  end
end
