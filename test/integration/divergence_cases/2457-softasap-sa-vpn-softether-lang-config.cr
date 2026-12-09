describe "divergence corpus" do
  it "replays 2457-softasap-sa-vpn-softether-lang-config" do
    expected, actual, report = divergence_transcripts(2457, "softasap-sa-vpn-softether-lang-config")
    assert_equal(expected, actual, report)
  end
end
