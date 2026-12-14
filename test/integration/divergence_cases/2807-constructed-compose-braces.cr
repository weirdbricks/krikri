describe "divergence corpus" do
  it "replays 2807-constructed-compose-braces" do
    expected, actual, report = divergence_transcripts(2807, "constructed-compose-braces")
    assert_equal(expected, actual, report)
  end
end
