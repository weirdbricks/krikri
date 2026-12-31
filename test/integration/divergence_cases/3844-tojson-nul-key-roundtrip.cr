describe "divergence corpus" do
  it "replays 3844-tojson-nul-key-roundtrip" do
    expected, actual, report = divergence_transcripts(3844, "tojson-nul-key-roundtrip")
    assert_equal(expected, actual, report)
  end
end
