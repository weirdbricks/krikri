describe "divergence corpus" do
  it "replays 3148-podman-container-validation" do
    expected, actual, report = divergence_transcripts(3148, "podman-container-validation")
    assert_equal(expected, actual, report)
  end
end
