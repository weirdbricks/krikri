describe "divergence corpus" do
  it "replays 3195-wahidsadik-apache-virtual-host" do
    expected, actual, report = divergence_transcripts(3195, "wahidsadik-apache-virtual-host")
    assert_equal(expected, actual, report)
  end
end
