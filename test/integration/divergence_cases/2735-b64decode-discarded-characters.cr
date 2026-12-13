describe "divergence corpus" do
  it "replays 2735-b64decode-discarded-characters" do
    expected, actual, report = divergence_transcripts(2735, "b64decode-discarded-characters")
    assert_equal(expected, actual, report)
  end
end
