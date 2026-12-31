describe "divergence corpus" do
  it "replays 3863-datatag-test-plugin-names" do
    expected, actual, report = divergence_transcripts(3863, "datatag-test-plugin-names")
    assert_equal(expected, actual, report)
  end
end
