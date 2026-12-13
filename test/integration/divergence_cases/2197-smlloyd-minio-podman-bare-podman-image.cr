describe "divergence corpus" do
  it "replays 2197-smlloyd-minio-podman-bare-podman-image" do
    expected, actual, report = divergence_transcripts(2197, "smlloyd-minio-podman-bare-podman-image")
    assert_equal(expected, actual, report)
  end
end
