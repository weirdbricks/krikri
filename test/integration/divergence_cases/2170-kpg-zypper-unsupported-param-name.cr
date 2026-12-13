describe "divergence corpus" do
  it "replays 2170-kpg-zypper-unsupported-param-name" do
    expected, actual, report = divergence_transcripts(2170, "kpg-zypper-unsupported-param-name")
    assert_equal(expected, actual, report)
  end
end
