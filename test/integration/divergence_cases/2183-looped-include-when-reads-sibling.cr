describe "divergence corpus" do
  it "replays 2183-looped-include-when-reads-sibling" do
    expected, actual, report = divergence_transcripts(2183, "looped-include-when-reads-sibling")
    assert_equal(expected, actual, report)
  end
end
