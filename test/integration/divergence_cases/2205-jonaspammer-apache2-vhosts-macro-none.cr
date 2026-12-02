describe "divergence corpus" do
  it "replays 2205-jonaspammer-apache2-vhosts-macro-none" do
    expected, actual, report = divergence_transcripts(2205, "jonaspammer-apache2-vhosts-macro-none")
    assert_equal(expected, actual, report)
  end
end
