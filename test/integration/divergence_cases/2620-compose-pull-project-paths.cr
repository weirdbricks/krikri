describe "divergence corpus" do
  it "replays 2620-compose-pull-project-paths" do
    expected, actual, report = divergence_transcripts(2620, "compose-pull-project-paths")
    assert_equal(expected, actual, report)
  end
end
