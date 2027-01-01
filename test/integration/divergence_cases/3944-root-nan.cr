describe "divergence corpus" do
  it "replays 3944-root-nan" do
    expected, actual, report = divergence_transcripts(3944, "root-nan")
    assert_equal(expected, actual, report)
  end
end
