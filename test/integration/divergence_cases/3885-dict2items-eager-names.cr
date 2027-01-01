describe "divergence corpus" do
  it "replays 3885-dict2items-eager-names" do
    expected, actual, report = divergence_transcripts(3885, "dict2items-eager-names")
    assert_equal(expected, actual, report)
  end
end
