describe "divergence corpus" do
  it "replays 2569-docker-login-daemon-api-store" do
    expected, actual, report = divergence_transcripts(2569, "docker-login-daemon-api-store")
    assert_equal(expected, actual, report)
  end
end
