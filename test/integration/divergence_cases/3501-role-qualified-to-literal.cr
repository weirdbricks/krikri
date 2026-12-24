describe "divergence corpus" do
  it "replays 3501-role-qualified-to-literal" do
    expected, actual, report = divergence_transcripts(3501, "role-qualified-to-literal")
    assert_equal(expected, actual, report)
  end
end
