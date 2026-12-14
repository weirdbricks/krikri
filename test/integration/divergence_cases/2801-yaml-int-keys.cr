describe "divergence corpus" do
  it "replays 2801-yaml-int-keys" do
    expected, actual, report = divergence_transcripts(2801, "yaml-int-keys")
    assert_equal(expected, actual, report)
  end
end
