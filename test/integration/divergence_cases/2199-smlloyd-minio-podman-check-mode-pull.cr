describe "divergence corpus" do
  it "replays 2199-smlloyd-minio-podman-check-mode-pull" do
    expected, actual, report = divergence_transcripts(2199, "smlloyd-minio-podman-check-mode-pull")
    assert_equal(expected, actual, report)
  end
end
