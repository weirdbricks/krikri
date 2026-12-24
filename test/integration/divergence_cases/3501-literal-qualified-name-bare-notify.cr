describe "divergence corpus" do
  it "replays 3501-literal-qualified-name-bare-notify" do
    expected, actual, report = divergence_transcripts(3501, "literal-qualified-name-bare-notify")
    assert_equal(expected, actual, report)
  end
end
