describe "divergence corpus" do
  it "replays 3044-stunnel-whole-span-trim-markers" do
    expected, actual, report = divergence_transcripts(3044, "stunnel-whole-span-trim-markers")
    assert_equal(expected, actual, report)
  end
end
