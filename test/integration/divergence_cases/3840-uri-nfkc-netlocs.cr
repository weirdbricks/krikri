describe "divergence corpus" do
  it "replays 3840-uri-nfkc-netlocs" do
    expected, actual, report = divergence_transcripts(3840, "uri-nfkc-netlocs")
    assert_equal(expected, actual, report)
  end
end
