describe "divergence corpus" do
  it "replays 3618-wire-plugin-result-nonfinite" do
    expected, actual, report = divergence_transcripts(3618, "wire-plugin-result-nonfinite")
    assert_equal(expected, actual, report)
  end
end
