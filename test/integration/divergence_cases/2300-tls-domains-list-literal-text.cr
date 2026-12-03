describe "divergence corpus" do
  it "replays 2300-tls-domains-list-literal-text" do
    expected, actual, report = divergence_transcripts(2300, "tls-domains-list-literal-text")
    assert_equal(expected, actual, report)
  end
end
