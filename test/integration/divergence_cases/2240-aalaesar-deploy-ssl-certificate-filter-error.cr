describe "divergence corpus" do
  it "replays 2240-aalaesar-deploy-ssl-certificate-filter-error" do
    expected, actual, report = divergence_transcripts(2240, "aalaesar-deploy-ssl-certificate-filter-error")
    assert_equal(expected, actual, report)
  end
end
