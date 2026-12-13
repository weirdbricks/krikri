describe "divergence corpus" do
  it "replays 2578-mysql-variables-connection-args" do
    expected, actual, report = divergence_transcripts(2578, "mysql-variables-connection-args")
    assert_equal(expected, actual, report)
  end
end
