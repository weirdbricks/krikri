describe "divergence corpus" do
  it "replays 2077-geerlingguy-rabbitmq-add-erlang-repository" do
    expected, actual, report = divergence_transcripts(2077, "geerlingguy-rabbitmq-add-erlang-repository")
    assert_equal(expected, actual, report)
  end
end
