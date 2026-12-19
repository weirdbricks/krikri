describe "divergence corpus" do
  it "replays 3108-uri-urn-url-tests" do
    expected, actual, report = divergence_transcripts(3108, "uri-urn-url-tests")
    assert_equal(expected, actual, report)
  end
end
