describe "divergence corpus" do
  it "replays 2371-jtprogru-hosts-when-netcommon-filter-deprecations" do
    expected, actual, report = divergence_transcripts(2371, "jtprogru-hosts-when-netcommon-filter-deprecations")
    assert_equal(expected, actual, report)
  end
end
