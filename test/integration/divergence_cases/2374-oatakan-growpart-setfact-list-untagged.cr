describe "divergence corpus" do
  it "replays 2374-oatakan-growpart-setfact-list-untagged" do
    expected, actual, report = divergence_transcripts(2374, "oatakan-growpart-setfact-list-untagged")
    assert_equal(expected, actual, report)
  end
end
