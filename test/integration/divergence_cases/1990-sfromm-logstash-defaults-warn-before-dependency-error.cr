describe "divergence corpus" do
  it "replays 1990-sfromm-logstash-defaults-warn-before-dependency-error" do
    expected, actual, report = divergence_transcripts(1990, "sfromm-logstash-defaults-warn-before-dependency-error")
    assert_equal(expected, actual, report)
  end
end
