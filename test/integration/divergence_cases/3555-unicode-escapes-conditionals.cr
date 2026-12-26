describe "divergence corpus" do
  it "replays 3555-unicode-escapes-conditionals" do
    expected, actual, report = divergence_transcripts(3555, "unicode-escapes-conditionals")
    assert_equal(expected, actual, report)
  end
end
