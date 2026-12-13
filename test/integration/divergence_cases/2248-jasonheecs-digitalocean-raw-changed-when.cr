describe "divergence corpus" do
  it "replays 2248-jasonheecs-digitalocean-raw-changed-when" do
    expected, actual, report = divergence_transcripts(2248, "jasonheecs-digitalocean-raw-changed-when")
    assert_equal(expected, actual, report)
  end
end
