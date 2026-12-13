describe "divergence corpus" do
  it "replays 2317-apt-name-from-block-scalar-fact" do
    expected, actual, report = divergence_transcripts(2317, "apt-name-from-block-scalar-fact")
    assert_equal(expected, actual, report)
  end
end
