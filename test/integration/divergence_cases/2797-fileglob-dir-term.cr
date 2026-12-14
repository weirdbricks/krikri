describe "divergence corpus" do
  it "replays 2797-fileglob-dir-term" do
    expected, actual, report = divergence_transcripts(2797, "fileglob-dir-term")
    assert_equal(expected, actual, report)
  end
end
