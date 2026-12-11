describe "divergence corpus" do
  it "replays 2638-docker-volume-argspec-native-types" do
    expected, actual, report = divergence_transcripts(2638, "docker-volume-argspec-native-types")
    assert_equal(expected, actual, report)
  end
end
