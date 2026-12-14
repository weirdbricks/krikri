# venv builders describe: serial! + shard_together! there keep one venv
# creation at a time (issue #2848).
describe "divergence corpus venv builders" do
  it "replays 2585-pip-chdir-relative-paths" do
    expected, actual, report = divergence_transcripts(2585, "pip-chdir-relative-paths")
    assert_equal(expected, actual, report)
  end
end
