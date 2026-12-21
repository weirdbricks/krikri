describe "divergence corpus" do
  it "replays 3148-podman-container-command-quadlet" do
    expected, actual, report = divergence_transcripts(3148, "podman-container-command-quadlet")
    assert_equal(expected, actual, report)
  end
end
