describe "divergence corpus" do
  it "replays 3522-xml-insert-root-match" do
    expected, actual, report = divergence_transcripts(3522, "xml-insert-root-match")
    assert_equal(expected, actual, report)
  end
end
