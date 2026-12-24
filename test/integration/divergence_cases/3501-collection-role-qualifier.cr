describe "divergence corpus" do
  it "replays 3501-collection-role-qualifier" do
    expected, actual, report = divergence_transcripts(3501, "collection-role-qualifier")
    assert_equal(expected, actual, report)
  end
end
