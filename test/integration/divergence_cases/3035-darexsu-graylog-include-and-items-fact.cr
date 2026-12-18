describe "divergence corpus" do
  it "replays 3035-darexsu-graylog-include-and-items-fact" do
    expected, actual, report = divergence_transcripts(3035, "darexsu-graylog-include-and-items-fact")
    assert_equal(expected, actual, report)
  end
end
