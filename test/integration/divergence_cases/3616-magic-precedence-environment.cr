describe "divergence corpus" do
  it "replays 3616-magic-precedence-environment" do
    expected, actual, report = divergence_transcripts(3616, "magic-precedence-environment")
    assert_equal(expected, actual, report)
  end
end
