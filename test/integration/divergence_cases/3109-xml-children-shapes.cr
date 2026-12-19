describe "divergence corpus" do
  it "replays 3109-xml-children-shapes" do
    expected, actual, report = divergence_transcripts(3109, "xml-children-shapes")
    assert_equal(expected, actual, report)
  end
end
