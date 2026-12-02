describe "divergence corpus" do
  it "replays 2186-kpg-podman-image-invalid-state" do
    expected, actual, report = divergence_transcripts(2186, "kpg-podman-image-invalid-state")
    assert_equal(expected, actual, report)
  end
end
