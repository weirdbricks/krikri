describe "divergence corpus" do
  it "replays 3307-conditional-escaped-quote" do
    expected, actual, report = divergence_transcripts(3307, "conditional-escaped-quote")
    assert_equal(expected, actual, report)
  end
end
