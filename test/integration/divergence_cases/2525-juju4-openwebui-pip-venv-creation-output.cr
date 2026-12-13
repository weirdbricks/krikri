describe "divergence corpus" do
  it "replays 2525-juju4-openwebui-pip-venv-creation-output" do
    expected, actual, report = divergence_transcripts(2525, "juju4-openwebui-pip-venv-creation-output")
    assert_equal(expected, actual, report)
  end
end
