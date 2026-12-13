describe "divergence corpus" do
  it "replays 2403-nodesource-continued-name-origin" do
    expected, actual, report = divergence_transcripts(2403, "nodesource-continued-name-origin")
    assert_equal(expected, actual, report)
  end
end
