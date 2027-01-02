describe "divergence corpus" do
  it "replays 3947-items2dict-bool-int-keys" do
    expected, actual, report = divergence_transcripts(3947, "items2dict-bool-int-keys")
    assert_equal(expected, actual, report)
  end
end
