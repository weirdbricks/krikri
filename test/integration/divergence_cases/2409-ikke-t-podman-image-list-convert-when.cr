describe "divergence corpus" do
  it "replays 2409-ikke-t-podman-image-list-convert-when" do
    expected, actual, report = divergence_transcripts(2409, "ikke-t-podman-image-list-convert-when")
    assert_equal(expected, actual, report)
  end
end
