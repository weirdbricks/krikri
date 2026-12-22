describe "divergence corpus" do
  it "replays 3222-galaxyproject-rabbitmq-user-check" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3222, "galaxyproject-rabbitmq-user-check")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
