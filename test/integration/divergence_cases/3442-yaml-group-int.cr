describe "divergence corpus" do
  it "replays 3442-yaml-group-int" do
    expected, actual, report = divergence_transcripts(3442, "yaml-group-int")
    assert_equal(expected, actual, report)
  end
end
