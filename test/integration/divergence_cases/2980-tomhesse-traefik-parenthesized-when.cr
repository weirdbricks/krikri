describe "divergence corpus" do
  it "replays 2980-tomhesse-traefik-parenthesized-when" do
    expected, actual, report = divergence_transcripts(2980, "tomhesse-traefik-parenthesized-when")
    assert_equal(expected, actual, report)
  end
end
