describe "divergence corpus" do
  it "replays 3106-unarchive-uri-src" do
    expected, actual, report = divergence_transcripts(3106, "unarchive-uri-src")
    assert_equal(expected, actual, report)
  end
end
