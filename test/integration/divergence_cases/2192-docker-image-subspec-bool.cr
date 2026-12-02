describe "divergence corpus" do
  it "replays 2192-docker-image-subspec-bool" do
    expected, actual, report = divergence_transcripts(2192, "docker-image-subspec-bool")
    assert_equal(expected, actual, report)
  end
end
