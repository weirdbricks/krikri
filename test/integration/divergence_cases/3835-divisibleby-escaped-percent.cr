describe "divergence corpus" do
  it "replays 3835-divisibleby-escaped-percent" do
    expected, actual, report = divergence_transcripts(3835, "divisibleby-escaped-percent")
    assert_equal(expected, actual, report)
  end
end
