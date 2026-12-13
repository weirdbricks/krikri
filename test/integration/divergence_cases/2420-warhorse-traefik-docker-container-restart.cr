describe "divergence corpus" do
  it "replays 2420-warhorse-traefik-docker-container-restart" do
    expected, actual, report = divergence_transcripts(2420, "warhorse-traefik-docker-container-restart")
    assert_equal(expected, actual, report)
  end
end
