describe "divergence corpus" do
  it "replays 3148-podman-container-lifecycle" do
    expected, actual, report = divergence_transcripts(3148, "podman-container-lifecycle")
    assert_equal(expected, actual, report)
  end
end
