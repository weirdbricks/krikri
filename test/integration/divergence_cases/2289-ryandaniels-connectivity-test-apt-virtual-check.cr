describe "divergence corpus" do
  it "replays 2289-ryandaniels-connectivity-test-apt-virtual-check" do
    expected, actual, report = divergence_transcripts(2289, "ryandaniels-connectivity-test-apt-virtual-check")
    assert_equal(expected, actual, report)
  end
end
