describe "divergence corpus" do
  it "replays 2020-arillso-logrotate-task-var-fact-origin" do
    expected, actual, report = divergence_transcripts(2020, "arillso-logrotate-task-var-fact-origin")
    assert_equal(expected, actual, report)
  end
end
