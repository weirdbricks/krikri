describe "divergence corpus" do
  it "replays 2493-hspaans-fd-directories-trailing-space" do
    expected, actual, report = divergence_transcripts(2493, "hspaans-fd-directories-trailing-space")
    assert_equal(expected, actual, report)
  end
end
