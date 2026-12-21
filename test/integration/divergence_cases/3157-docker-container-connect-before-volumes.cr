describe "divergence corpus" do
  it "replays 3157-docker-container-connect-before-volumes" do
    expected, actual, report = divergence_transcripts(3157, "docker-container-connect-before-volumes")
    assert_equal(expected, actual, report)
  end
end
