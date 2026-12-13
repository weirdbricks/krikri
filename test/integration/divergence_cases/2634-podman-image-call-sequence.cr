describe "divergence corpus" do
  it "replays 2634-podman-image-call-sequence" do
    expected, actual, report = divergence_transcripts(2634, "podman-image-call-sequence")
    assert_equal(expected, actual, report)
  end
end
