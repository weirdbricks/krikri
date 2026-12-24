describe "divergence corpus" do
  it "replays 3493-xml-insertafter-cross-parent" do
    expected, actual, report = divergence_transcripts(3493, "xml-insertafter-cross-parent")
    assert_equal(expected, actual, report)
  end
end
