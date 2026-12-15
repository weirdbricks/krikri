describe "divergence corpus" do
  it "replays 2872-groupby-list-attribute" do
    expected, actual, report = divergence_transcripts(2872, "groupby-list-attribute")
    assert_equal(expected, actual, report)
  end
end
