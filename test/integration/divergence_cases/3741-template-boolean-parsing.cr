describe "divergence corpus" do
  it "replays 3741-template-boolean-parsing" do
    expected, actual, report = divergence_transcripts(3741, "template-boolean-parsing")
    assert_equal(expected, actual, report)
  end
end
