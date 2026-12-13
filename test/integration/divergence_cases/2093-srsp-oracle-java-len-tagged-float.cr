describe "divergence corpus" do
  it "replays 2093-srsp-oracle-java-len-tagged-float" do
    expected, actual, report = divergence_transcripts(2093, "srsp-oracle-java-len-tagged-float")
    assert_equal(expected, actual, report)
  end
end
