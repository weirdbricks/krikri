describe "divergence corpus" do
  it "replays 2110-nvm-node-find-symlink-fields" do
    expected, actual, report = divergence_transcripts(2110, "nvm-node-find-symlink-fields")
    assert_equal(expected, actual, report)
  end
end
