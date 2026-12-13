describe "divergence corpus" do
  it "replays 2693-block-attribute-allowlist" do
    expected, actual, report = divergence_transcripts(2693, "block-attribute-allowlist")
    assert_equal(expected, actual, report)
  end
end
