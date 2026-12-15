describe "divergence corpus" do
  it "replays 2903-gather-facts-implicit-always-tag" do
    expected, actual, report = divergence_transcripts(2903, "gather-facts-implicit-always-tag")
    assert_equal(expected, actual, report)
  end
end
