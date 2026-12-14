# venv builders describe: serial! + shard_together! there keep one venv
# creation at a time (issue #2848).
describe "divergence corpus venv builders" do
  it "replays 2525-juju4-openwebui-pip-venv-creation-output" do
    expected, actual, report = divergence_transcripts(2525, "juju4-openwebui-pip-venv-creation-output")
    assert_equal(expected, actual, report)
  end
end
