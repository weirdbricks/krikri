describe "divergence corpus" do
  it "replays 3190-kurron-rabbitmq-bare-rabbitmq-plugin-check" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3190, "kurron-rabbitmq-bare-rabbitmq-plugin-check")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
