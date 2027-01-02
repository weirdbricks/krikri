describe "divergence corpus" do
  it "replays 3956-role-filter-probe-rerun" do
    expected, actual, report = divergence_transcripts(3956, "role-filter-probe-rerun")
    assert_equal(expected, actual, report)
  end
end
