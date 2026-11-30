describe "divergence corpus" do
  it "replays 2063-arillso-hosts-netcommon-filter-deprecations" do
    expected, actual, report = divergence_transcripts(2063, "arillso-hosts-netcommon-filter-deprecations")
    assert_equal(expected, actual, report)
  end
end
