describe "divergence corpus" do
  it "replays 3970-dict2items-none-key-serialization" do
    expected, actual, report = divergence_transcripts(3970, "dict2items-none-key-serialization")
    assert_equal(expected, actual, report)
  end
end
