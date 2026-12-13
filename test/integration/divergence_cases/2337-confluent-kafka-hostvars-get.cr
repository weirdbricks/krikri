describe "divergence corpus" do
  it "replays 2337-confluent-kafka-hostvars-get" do
    expected, actual, report = divergence_transcripts(2337, "confluent-kafka-hostvars-get")
    assert_equal(expected, actual, report)
  end
end
