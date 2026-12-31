describe "divergence corpus" do
  it "replays 3836-divisibleby-incomplete-format" do
    expected, actual, report = divergence_transcripts(3836, "divisibleby-incomplete-format")
    assert_equal(expected, actual, report)
  end
end
