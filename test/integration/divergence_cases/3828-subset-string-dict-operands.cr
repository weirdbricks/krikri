describe "divergence corpus" do
  it "replays 3828-subset-string-dict-operands" do
    expected, actual, report = divergence_transcripts(3828, "subset-string-dict-operands")
    assert_equal(expected, actual, report)
  end
end
