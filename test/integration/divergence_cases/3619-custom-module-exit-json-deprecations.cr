describe "divergence corpus" do
  it "replays 3619-custom-module-exit-json-deprecations" do
    expected, actual, report = divergence_transcripts(3619, "custom-module-exit-json-deprecations")
    assert_equal(expected, actual, report)
  end
end
