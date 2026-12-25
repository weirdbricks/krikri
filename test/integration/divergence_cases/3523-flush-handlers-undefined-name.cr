describe "divergence corpus" do
  it "replays 3523-flush-handlers-undefined-name" do
    expected, actual, report = divergence_transcripts(3523, "flush-handlers-undefined-name")
    assert_equal(expected, actual, report)
  end
end
