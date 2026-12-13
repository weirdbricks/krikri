describe "divergence corpus" do
  it "replays 2302-buluma-debug-vars-ssh-session" do
    expected, actual, report = divergence_transcripts(2302, "buluma-debug-vars-ssh-session")
    assert_equal(expected, actual, report)
  end
end
