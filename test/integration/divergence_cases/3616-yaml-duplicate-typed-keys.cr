describe "divergence corpus" do
  it "replays 3616-yaml-duplicate-typed-keys" do
    expected, actual, report = divergence_transcripts(3616, "yaml-duplicate-typed-keys")
    assert_equal(expected, actual, report)
  end
end
