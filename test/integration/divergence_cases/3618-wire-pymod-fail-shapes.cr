describe "divergence corpus" do
  it "replays 3618-wire-pymod-fail-shapes" do
    expected, actual, report = divergence_transcripts(3618, "wire-pymod-fail-shapes")
    assert_equal(expected, actual, report)
  end
end
