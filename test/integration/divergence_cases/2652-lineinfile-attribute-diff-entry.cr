describe "divergence corpus" do
  it "replays 2652-lineinfile-attribute-diff-entry" do
    expected, actual, report = divergence_transcripts(2652, "lineinfile-attribute-diff-entry")
    assert_equal(expected, actual, report)
  end
end
