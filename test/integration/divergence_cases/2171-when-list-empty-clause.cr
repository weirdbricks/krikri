describe "divergence corpus" do
  it "replays 2171-when-list-empty-clause" do
    expected, actual, report = divergence_transcripts(2171, "when-list-empty-clause")
    assert_equal(expected, actual, report)
  end
end
