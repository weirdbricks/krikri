describe "divergence corpus" do
  it "replays 3420-module-style-mention" do
    expected, actual, report = divergence_transcripts(3420, "module-style-mention")
    assert_equal(expected, actual, report)
  end
end
