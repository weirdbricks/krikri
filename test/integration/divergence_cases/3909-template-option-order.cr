describe "divergence corpus" do
  it "replays 3909-template-option-order" do
    expected, actual, report = divergence_transcripts(3909, "template-option-order")
    assert_equal(expected, actual, report)
  end
end
