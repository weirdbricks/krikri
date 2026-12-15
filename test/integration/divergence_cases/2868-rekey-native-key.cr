describe "divergence corpus" do
  it "replays 2868-rekey-native-key" do
    expected, actual, report = divergence_transcripts(2868, "rekey-native-key")
    assert_equal(expected, actual, report)
  end
end
