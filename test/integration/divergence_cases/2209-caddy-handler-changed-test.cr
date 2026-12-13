describe "divergence corpus" do
  it "replays 2209-caddy-handler-changed-test" do
    expected, actual, report = divergence_transcripts(2209, "caddy-handler-changed-test")
    assert_equal(expected, actual, report)
  end
end
