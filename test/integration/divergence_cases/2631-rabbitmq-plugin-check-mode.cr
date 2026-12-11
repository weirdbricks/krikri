describe "divergence corpus" do
  it "replays 2631-rabbitmq-plugin-check-mode" do
    expected, actual, report = divergence_transcripts(2631, "rabbitmq-plugin-check-mode")
    assert_equal(expected, actual, report)
  end
end
