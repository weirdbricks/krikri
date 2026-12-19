describe "divergence corpus" do
  it "replays 3085-xml-autocreate-default-namespace" do
    expected, actual, report = divergence_transcripts(3085, "xml-autocreate-default-namespace")
    assert_equal(expected, actual, report)
  end
end
