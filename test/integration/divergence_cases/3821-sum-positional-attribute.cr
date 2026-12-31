describe "divergence corpus" do
  it "replays 3821-sum-positional-attribute" do
    expected, actual, report = divergence_transcripts(3821, "sum-positional-attribute")
    assert_equal(expected, actual, report)
  end
end
