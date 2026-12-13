describe "divergence corpus" do
  it "replays 2417-ansibleguy-sw-nextcloud-assert-that-var-cause" do
    expected, actual, report = divergence_transcripts(2417, "ansibleguy-sw-nextcloud-assert-that-var-cause")
    assert_equal(expected, actual, report)
  end
end
