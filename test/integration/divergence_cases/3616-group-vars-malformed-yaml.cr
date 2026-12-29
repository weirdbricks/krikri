describe "divergence corpus" do
  it "replays 3616-group-vars-malformed-yaml" do
    expected, actual, report = divergence_transcripts(3616, "group-vars-malformed-yaml")
    assert_equal(expected, actual, report)
  end
end
