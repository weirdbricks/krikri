describe "divergence corpus" do
  it "replays 2439-hampusstrom-headscale-version-test-set-fact" do
    expected, actual, report = divergence_transcripts(2439, "hampusstrom-headscale-version-test-set-fact")
    assert_equal(expected, actual, report)
  end
end
