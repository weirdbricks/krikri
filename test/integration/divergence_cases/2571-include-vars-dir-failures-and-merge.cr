describe "divergence corpus" do
  it "replays 2571-include-vars-dir-failures-and-merge" do
    expected, actual, report = divergence_transcripts(2571, "include-vars-dir-failures-and-merge")
    assert_equal(expected, actual, report)
  end
end
