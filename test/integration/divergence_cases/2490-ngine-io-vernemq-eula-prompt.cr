describe "divergence corpus" do
  it "replays 2490-ngine-io-vernemq-eula-prompt" do
    expected, actual, report = divergence_transcripts(2490, "ngine-io-vernemq-eula-prompt")
    assert_equal(expected, actual, report)
  end
end
