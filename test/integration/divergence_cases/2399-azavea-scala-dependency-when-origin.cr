describe "divergence corpus" do
  it "replays 2399-azavea-scala-dependency-when-origin" do
    expected, actual, report = divergence_transcripts(2399, "azavea-scala-dependency-when-origin")
    assert_equal(expected, actual, report)
  end
end
