describe "divergence corpus" do
  it "replays 2746-password-lookup-options" do
    expected, actual, report = divergence_transcripts(2746, "password-lookup-options")
    assert_equal(expected, actual, report)
  end
end
