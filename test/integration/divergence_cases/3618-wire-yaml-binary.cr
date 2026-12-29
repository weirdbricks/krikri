describe "divergence corpus" do
  it "replays 3618-wire-yaml-binary" do
    expected, actual, report = divergence_transcripts(3618, "wire-yaml-binary")
    assert_equal(expected, actual, report)
  end
end
