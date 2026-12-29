describe "divergence corpus" do
  it "replays 3625-comma-string-tags" do
    expected, actual, report = divergence_transcripts(3625, "comma-string-tags")
    assert_equal(expected, actual, report)
  end
end
