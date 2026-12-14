describe "divergence corpus" do
  it "replays 2770-items2dict-int-keys" do
    expected, actual, report = divergence_transcripts(2770, "items2dict-int-keys")
    assert_equal(expected, actual, report)
  end
end
