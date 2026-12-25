describe "divergence corpus" do
  it "replays 3442-toml-child-int" do
    expected, actual, report = divergence_transcripts(3442, "toml-child-int")
    assert_equal(expected, actual, report)
  end
end
