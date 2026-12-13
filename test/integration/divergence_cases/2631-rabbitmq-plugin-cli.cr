describe "divergence corpus" do
  it "replays 2631-rabbitmq-plugin-cli" do
    expected, actual, report = divergence_transcripts(2631, "rabbitmq-plugin-cli")
    assert_equal(expected, actual, report)
  end
end
