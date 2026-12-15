describe "divergence corpus" do
  it "replays 2859-template-lookup-native-type" do
    expected, actual, report = divergence_transcripts(2859, "template-lookup-native-type")
    assert_equal(expected, actual, report)
  end
end
