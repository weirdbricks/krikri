describe "divergence corpus" do
  it "replays 2263-bodsch-syslog-ng-env-shebang-module" do
    expected, actual, report = divergence_transcripts(2263, "bodsch-syslog-ng-env-shebang-module")
    assert_equal(expected, actual, report)
  end
end
