describe "divergence corpus" do
  it "replays 2734-from-yaml-multi-document" do
    expected, actual, report = divergence_transcripts(2734, "from-yaml-multi-document")
    assert_equal(expected, actual, report)
  end
end
