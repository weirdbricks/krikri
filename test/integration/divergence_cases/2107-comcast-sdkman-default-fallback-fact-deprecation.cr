describe "divergence corpus" do
  it "replays 2107-comcast-sdkman-default-fallback-fact-deprecation" do
    expected, actual, report = divergence_transcripts(2107, "comcast-sdkman-default-fallback-fact-deprecation")
    assert_equal(expected, actual, report)
  end
end
