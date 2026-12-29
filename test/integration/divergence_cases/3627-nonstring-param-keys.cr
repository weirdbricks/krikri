describe "divergence corpus" do
  it "replays 3627-nonstring-param-keys" do
    expected, actual, report = divergence_transcripts(3627, "nonstring-param-keys")
    assert_equal(expected, actual, report)
  end
end
