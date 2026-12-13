describe "divergence corpus" do
  it "replays 2327-nl2go-template-read-delegate" do
    expected, actual, report = divergence_transcripts(2327, "nl2go-template-read-delegate")
    assert_equal(expected, actual, report)
  end
end
