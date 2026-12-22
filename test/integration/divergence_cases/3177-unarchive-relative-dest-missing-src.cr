describe "divergence corpus" do
  it "replays 3177-unarchive-relative-dest-missing-src" do
    expected, actual, report = divergence_transcripts(3177, "unarchive-relative-dest-missing-src")
    assert_equal(expected, actual, report)
  end
end
