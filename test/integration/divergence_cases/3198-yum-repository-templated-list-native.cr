describe "divergence corpus" do
  it "replays 3198-yum-repository-templated-list-native" do
    expected, actual, report = divergence_transcripts(3198, "yum-repository-templated-list-native")
    assert_equal(expected, actual, report)
  end
end
