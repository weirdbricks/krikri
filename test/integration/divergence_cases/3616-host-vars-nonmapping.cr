describe "divergence corpus" do
  it "replays 3616-host-vars-nonmapping" do
    expected, actual, report = divergence_transcripts(3616, "host-vars-nonmapping")
    assert_equal(expected, actual, report)
  end
end
