describe "divergence corpus" do
  it "replays 3940-items2dict-arg-validation" do
    expected, actual, report = divergence_transcripts(3940, "items2dict-arg-validation")
    assert_equal(expected, actual, report)
  end
end
