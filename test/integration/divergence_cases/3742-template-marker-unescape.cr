describe "divergence corpus" do
  it "replays 3742-template-marker-unescape" do
    expected, actual, report = divergence_transcripts(3742, "template-marker-unescape")
    assert_equal(expected, actual, report)
  end
end
