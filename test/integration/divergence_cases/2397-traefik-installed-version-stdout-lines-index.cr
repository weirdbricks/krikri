describe "divergence corpus" do
  it "replays 2397-traefik-installed-version-stdout-lines-index" do
    expected, actual, report = divergence_transcripts(2397, "traefik-installed-version-stdout-lines-index")
    assert_equal(expected, actual, report)
  end
end
