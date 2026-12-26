describe "divergence corpus" do
  it "replays 3574-json-source-origins" do
    expected, actual, report = divergence_transcripts(3574, "json-source-origins")
    assert_equal(expected, actual, report)
  end
end
