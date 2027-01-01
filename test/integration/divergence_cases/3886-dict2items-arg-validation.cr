describe "divergence corpus" do
  it "replays 3886-dict2items-arg-validation" do
    expected, actual, report = divergence_transcripts(3886, "dict2items-arg-validation")
    assert_equal(expected, actual, report)
  end
end
