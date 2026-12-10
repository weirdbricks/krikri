describe "divergence corpus" do
  it "replays 2512-elan-opencast-repository-percent-int-undefined" do
    expected, actual, report = divergence_transcripts(2512, "elan-opencast-repository-percent-int-undefined")
    assert_equal(expected, actual, report)
  end
end
