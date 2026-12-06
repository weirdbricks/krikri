describe "divergence corpus" do
  it "replays 2414-ikke-t-podman-image-pull-no-log-error-block" do
    expected, actual, report = divergence_transcripts(2414, "ikke-t-podman-image-pull-no-log-error-block")
    assert_equal(expected, actual, report)
  end
end
