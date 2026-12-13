describe "divergence corpus" do
  it "replays 2097-openmicroscopy-network-cloud-interfaces-check-order" do
    expected, actual, report = divergence_transcripts(2097, "openmicroscopy-network-cloud-interfaces-check-order")
    assert_equal(expected, actual, report)
  end
end
