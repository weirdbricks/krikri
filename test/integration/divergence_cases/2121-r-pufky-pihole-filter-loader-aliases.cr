describe "divergence corpus" do
  it "replays 2121-r-pufky-pihole-filter-loader-aliases" do
    expected, actual, report = divergence_transcripts(2121, "r-pufky-pihole-filter-loader-aliases")
    assert_equal(expected, actual, report)
  end
end
