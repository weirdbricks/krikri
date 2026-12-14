describe "divergence corpus" do
  it "replays 2820-collection-role-path-import" do
    expected, actual, report = divergence_transcripts(2820, "collection-role-path-import")
    assert_equal(expected, actual, report)
  end
end
