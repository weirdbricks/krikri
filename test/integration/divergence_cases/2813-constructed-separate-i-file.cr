describe "divergence corpus" do
  it "replays 2813-constructed-separate-i-file" do
    expected, actual, report = divergence_transcripts(2813, "constructed-separate-i-file")
    assert_equal(expected, actual, report)
  end
end
