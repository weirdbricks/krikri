describe "divergence corpus" do
  it "replays 2438-entercloudsuite-ansible-cfssl-create-certs-show-vars-certificate-directive" do
    expected, actual, report = divergence_transcripts(2438, "entercloudsuite-ansible-cfssl-create-certs-show-vars-certificate-directive")
    assert_equal(expected, actual, report)
  end
end
