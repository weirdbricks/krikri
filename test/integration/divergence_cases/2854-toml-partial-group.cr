describe "divergence corpus" do
  it "replays 2854-toml-partial-group" do
    expected, actual, report = divergence_transcripts(2854, "toml-partial-group")
    assert_equal(expected, actual, report)
  end
end
