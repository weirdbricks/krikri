describe "divergence corpus" do
  it "replays 3084-xml-namespaces-argument" do
    expected, actual, report = divergence_transcripts(3084, "xml-namespaces-argument")
    assert_equal(expected, actual, report)
  end
end
