describe "divergence corpus" do
  it "replays 3442-toml-plugin-empty" do
    expected, actual, report = divergence_transcripts(3442, "toml-plugin-empty")
    assert_equal(expected, actual, report)
  end
end
