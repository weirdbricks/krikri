describe "divergence corpus" do
  it "replays 2415-ikke-t-podman-image-pull-latest-tag" do
    expected, actual, report = divergence_transcripts(2415, "ikke-t-podman-image-pull-latest-tag")
    assert_equal(expected, actual, report)
  end
end
