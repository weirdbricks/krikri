describe "divergence corpus" do
  it "replays 2552-dpkg-selections-check-rc-and-expansion" do
    expected, actual, report = divergence_transcripts(2552, "dpkg-selections-check-rc-and-expansion")
    assert_equal(expected, actual, report)
  end
end
