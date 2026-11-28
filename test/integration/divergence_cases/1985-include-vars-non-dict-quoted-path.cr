describe "divergence corpus" do
  it "replays 1985-include-vars-non-dict-quoted-path" do
    expected, actual, report = divergence_transcripts(1985, "include-vars-non-dict-quoted-path")
    assert_equal(expected, actual, report)
  end
end
