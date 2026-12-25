describe "divergence corpus" do
  it "replays 3523-listen-undefined-name" do
    expected, actual, report = divergence_transcripts(3523, "listen-undefined-name")
    assert_equal(expected, actual, report)
  end
end
