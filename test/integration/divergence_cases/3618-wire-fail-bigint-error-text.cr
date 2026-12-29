describe "divergence corpus" do
  it "replays 3618-wire-fail-bigint-error-text" do
    expected, actual, report = divergence_transcripts(3618, "wire-fail-bigint-error-text")
    assert_equal(expected, actual, report)
  end
end
