describe "divergence corpus" do
  it "replays 3628-action-precheck-native-str-arg" do
    expected, actual, report = divergence_transcripts(3628, "action-precheck-native-str-arg")
    assert_equal(expected, actual, report)
  end
end
