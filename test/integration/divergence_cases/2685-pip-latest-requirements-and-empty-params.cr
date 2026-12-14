# venv builders describe: serial! + shard_together! there keep one venv
# creation at a time (issue #2848).
describe "divergence corpus venv builders" do
  it "replays 2685-pip-latest-requirements-and-empty-params" do
    expected, actual, report = divergence_transcripts(2685, "pip-latest-requirements-and-empty-params")
    assert_equal(expected, actual, report)
  end
end
