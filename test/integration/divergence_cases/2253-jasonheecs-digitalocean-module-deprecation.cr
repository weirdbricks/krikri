describe "divergence corpus" do
  it "replays 2253-jasonheecs-digitalocean-module-deprecation" do
    expected, actual, report = divergence_transcripts(2253, "jasonheecs-digitalocean-module-deprecation")
    assert_equal(expected, actual, report)
  end
end
