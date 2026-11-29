describe "divergence corpus" do
  it "replays 2031-arillso-traefik-setup-create-traefik-directory" do
    expected, actual, report = divergence_transcripts(2031, "arillso-traefik-setup-create-traefik-directory")
    assert_equal(expected, actual, report)
  end
end
