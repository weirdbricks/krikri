describe "divergence corpus" do
  it "replays 2429-textbelt-uri-duplicate-response-header" do
    expected, actual, report = divergence_transcripts(2429, "textbelt-uri-duplicate-response-header")
    assert_equal(expected, actual, report)
  end
end
