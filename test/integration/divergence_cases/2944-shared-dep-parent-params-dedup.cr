describe "divergence corpus" do
  it "replays 2944-shared-dep-parent-params-dedup" do
    expected, actual, report = divergence_transcripts(2944, "shared-dep-parent-params-dedup")
    assert_equal(expected, actual, report)
  end
end
