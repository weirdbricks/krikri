describe "divergence corpus" do
  it "replays 2079-geerlingguy-rabbitmq-add-erlang-repository-check-mode" do
    expected, actual, report = divergence_transcripts(2079, "geerlingguy-rabbitmq-add-erlang-repository-check-mode")
    assert_equal(expected, actual, report)
  end
end
