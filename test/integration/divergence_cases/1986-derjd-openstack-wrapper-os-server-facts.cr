describe "divergence corpus" do
  it "replays 1986-derjd-openstack-wrapper-os-server-facts" do
    expected, actual, report = divergence_transcripts(1986, "derjd-openstack-wrapper-os-server-facts")
    assert_equal(expected, actual, report)
  end
end
