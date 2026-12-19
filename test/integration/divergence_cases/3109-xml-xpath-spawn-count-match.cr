describe "divergence corpus" do
  it "replays 3109-xml-xpath-spawn-count-match" do
    expected, actual, report = divergence_transcripts(3109, "xml-xpath-spawn-count-match")
    assert_equal(expected, actual, report)
  end
end
