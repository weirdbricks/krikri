describe "divergence corpus" do
  it "replays 2871-xmlattr" do
    expected, actual, report = divergence_transcripts(2871, "xmlattr")
    assert_equal(expected, actual, report)
  end
end
