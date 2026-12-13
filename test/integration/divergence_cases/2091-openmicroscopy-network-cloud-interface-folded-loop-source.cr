describe "divergence corpus" do
  it "replays 2091-openmicroscopy-network-cloud-interface-folded-loop-source" do
    expected, actual, report = divergence_transcripts(2091, "openmicroscopy-network-cloud-interface-folded-loop-source")
    assert_equal(expected, actual, report)
  end
end
