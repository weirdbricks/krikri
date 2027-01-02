describe "divergence corpus" do
  it "replays 3988-template-tag-close-balance" do
    expected, actual, report = divergence_transcripts(3988, "template-tag-close-balance")
    assert_equal(expected, actual, report)
  end
end
