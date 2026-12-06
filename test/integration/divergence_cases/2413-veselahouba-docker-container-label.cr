describe "divergence corpus" do
  it "replays 2413-veselahouba-docker-container-label" do
    expected, actual, report = divergence_transcripts(2413, "veselahouba-docker-container-label")
    assert_equal(expected, actual, report)
  end
end
