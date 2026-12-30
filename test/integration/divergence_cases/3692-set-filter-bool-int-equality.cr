describe "divergence corpus" do
  it "replays 3692-set-filter-bool-int-equality" do
    expected, actual, report = divergence_transcripts(3692, "set-filter-bool-int-equality")
    assert_equal(expected, actual, report)
  end
end
