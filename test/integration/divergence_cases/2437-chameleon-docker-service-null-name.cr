describe "divergence corpus" do
  it "replays 2437-chameleon-docker-service-null-name" do
    expected, actual, report = divergence_transcripts(2437, "chameleon-docker-service-null-name")
    assert_equal(expected, actual, report)
  end
end
