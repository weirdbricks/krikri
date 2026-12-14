describe "divergence corpus" do
  it "replays 2826-action-mapping-collection" do
    expected, actual, report = divergence_transcripts(2826, "action-mapping-collection")
    assert_equal(expected, actual, report)
  end
end
