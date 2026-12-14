# venv builders describe: serial! + shard_together! there keep one venv
# creation at a time (issue #2848).
describe "divergence corpus venv builders" do
  it "replays 2687-pip-umask-octal-and-venv-command" do
    expected, actual, report = divergence_transcripts(2687, "pip-umask-octal-and-venv-command")
    assert_equal(expected, actual, report)
  end
end
