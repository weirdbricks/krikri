describe "divergence corpus" do
  it "replays 2228-mrlesmithjr-rabbitmq-install-plugins" do
    expected, actual, report = divergence_transcripts(2228, "mrlesmithjr-rabbitmq-install-plugins")
    assert_equal(expected, actual, report)
  end
end
