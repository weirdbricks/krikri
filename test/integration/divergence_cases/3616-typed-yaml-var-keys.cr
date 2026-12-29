describe "divergence corpus" do
  it "replays 3616-typed-yaml-var-keys" do
    expected, actual, report = divergence_transcripts(3616, "typed-yaml-var-keys")
    assert_equal(expected, actual, report)
  end
end
