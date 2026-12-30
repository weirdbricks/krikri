describe "divergence corpus" do
  it "replays 3682-realpath-dangling-symlink" do
    expected, actual, report = divergence_transcripts(3682, "realpath-dangling-symlink")
    assert_equal(expected, actual, report)
  end
end
