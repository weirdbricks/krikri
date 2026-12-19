describe "divergence corpus" do
  it "replays 3086-xml-xpath-error-shapes" do
    expected, actual, report = divergence_transcripts(3086, "xml-xpath-error-shapes")
    assert_equal(expected, actual, report)
  end
end
