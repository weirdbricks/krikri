describe "divergence corpus" do
  it "replays 2507-docker-compose-pull-mutually-exclusive" do
    expected, actual, report = divergence_transcripts(2507, "docker-compose-pull-mutually-exclusive")
    assert_equal(expected, actual, report)
  end
end
