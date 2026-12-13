describe "divergence corpus" do
  it "replays 2070-bertvv-bind-bare-ipaddr-filter-deprecations" do
    expected, actual, report = divergence_transcripts(2070, "bertvv-bind-bare-ipaddr-filter-deprecations")
    assert_equal(expected, actual, report)
  end
end
