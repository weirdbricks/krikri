describe "divergence corpus" do
  it "replays 3074-unarchive-tilde-controller-src" do
    expected, actual, report = divergence_transcripts(3074, "unarchive-tilde-controller-src")
    assert_equal(expected, actual, report)
  end
end
