describe "divergence corpus" do
  it "replays 3553-collection-lookup-plugin" do
    expected, actual, report = divergence_transcripts(3553, "collection-lookup-plugin")
    assert_equal(expected, actual, report)
  end
end
