describe "divergence corpus" do
  it "replays 3616-group-vars-nonmapping" do
    expected, actual, report = divergence_transcripts(3616, "group-vars-nonmapping")
    assert_equal(expected, actual, report)
  end
end
