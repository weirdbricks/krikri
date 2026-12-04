describe "divergence corpus" do
  it "replays 2331-nl2go-template-map-check-delegate" do
    expected, actual, report = divergence_transcripts(2331, "nl2go-template-map-check-delegate")
    assert_equal(expected, actual, report)
  end
end
