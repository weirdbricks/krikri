describe "divergence corpus" do
  it "replays 3736-template-empty-src-search" do
    expected, actual, report = divergence_transcripts(3736, "template-empty-src-search")
    assert_equal(expected, actual, report)
  end
end
