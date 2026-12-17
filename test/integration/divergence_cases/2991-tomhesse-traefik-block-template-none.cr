describe "divergence corpus" do
  it "replays 2991-tomhesse-traefik-block-template-none" do
    expected, actual, report = divergence_transcripts(2991, "tomhesse-traefik-block-template-none")
    assert_equal(expected, actual, report)
  end
end
