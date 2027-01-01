describe "divergence corpus" do
  it "replays 3939-dict2items-none-name" do
    expected, actual, report = divergence_transcripts(3939, "dict2items-none-name")
    assert_equal(expected, actual, report)
  end
end
