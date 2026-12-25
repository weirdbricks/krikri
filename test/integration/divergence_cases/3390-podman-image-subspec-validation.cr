describe "divergence corpus" do
  it "replays 3390-podman-image-subspec-validation" do
    expected, actual, report = divergence_transcripts(3390, "podman-image-subspec-validation")
    assert_equal(expected, actual, report)
  end
end
