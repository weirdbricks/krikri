describe "divergence corpus" do
  it "replays 3618-wire-args-templated" do
    expected, actual, report = divergence_transcripts(3618, "wire-args-templated")
    assert_equal(expected, actual, report)
  end
end
