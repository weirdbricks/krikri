describe "divergence corpus" do
  it "replays 2049-kpg-template-unread-var-lookup-side-effect" do
    expected, actual, report = divergence_transcripts(2049, "kpg-template-unread-var-lookup-side-effect")
    assert_equal(expected, actual, report)
  end
end
