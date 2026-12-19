describe "divergence corpus" do
  it "replays 3109-xml-empty-namespace-prefix" do
    expected, actual, report = divergence_transcripts(3109, "xml-empty-namespace-prefix")
    assert_equal(expected, actual, report)
  end
end
