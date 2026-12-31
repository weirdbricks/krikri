describe "divergence corpus" do
  it "replays 3760-quoted-alias-json-string" do
    expected, actual, report = divergence_transcripts(3760, "quoted-alias-json-string")
    assert_equal(expected, actual, report)
  end
end
