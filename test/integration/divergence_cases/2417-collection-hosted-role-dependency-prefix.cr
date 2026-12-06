describe "divergence corpus" do
  it "replays 2417-collection-hosted-role-dependency-prefix" do
    expected, actual, report = divergence_transcripts(2417, "collection-hosted-role-dependency-prefix")
    assert_equal(expected, actual, report)
  end
end
