describe "divergence corpus" do
  it "replays 3866-numeric-attr-string-keys" do
    expected, actual, report = divergence_transcripts(3866, "numeric-attr-string-keys")
    assert_equal(expected, actual, report)
  end
end
