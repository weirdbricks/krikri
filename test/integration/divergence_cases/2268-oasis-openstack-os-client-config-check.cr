describe "divergence corpus" do
  it "replays 2268-oasis-openstack-os-client-config-check" do
    expected, actual, report = divergence_transcripts(2268, "oasis-openstack-os-client-config-check")
    assert_equal(expected, actual, report)
  end
end
