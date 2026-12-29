describe "divergence corpus" do
  it "replays 3618-lookup-wantlist-truthy" do
    expected, actual, report = divergence_transcripts(3618, "lookup-wantlist-truthy")
    assert_equal(expected, actual, report)
  end
end
