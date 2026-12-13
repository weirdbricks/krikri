describe "divergence corpus" do
  it "replays 2687-pip-umask-octal-and-venv-command" do
    expected, actual, report = divergence_transcripts(2687, "pip-umask-octal-and-venv-command")
    assert_equal(expected, actual, report)
  end
end
