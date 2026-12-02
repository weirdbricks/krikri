describe "divergence corpus" do
  it "replays 2214-apt-key-inline-data-extraction" do
    expected, actual, report = divergence_transcripts(2214, "apt-key-inline-data-extraction")
    assert_equal(expected, actual, report)
  end
end
