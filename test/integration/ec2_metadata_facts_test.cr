require "../minitest_helper"

# ec2_metadata_facts only makes sense on a real EC2 instance (IMDS lives
# at a link-local address that doesn't exist anywhere else) - this dev/CI
# box isn't one, so only the "can't reach IMDS" failure path is
# exercisable here. The full tree-walk/fact-flattening logic needs live
# verification on a real EC2 host - see KNOWN_MISSING.md.

describe "ec2_metadata_facts plugin" do
  it "fails cleanly when the metadata service is unreachable" do
    # KRIKRI_EC2_METADATA_TIMEOUT_SECONDS=1 is test-only tuning: off EC2
    # the token PUT waits out the plugin's connect timeout before
    # failing, and this spec only pins the clean-failure shape, which a
    # 1s timeout exercises identically. The plugin's production default
    # is untouched.
    ENV["KRIKRI_EC2_METADATA_TIMEOUT_SECONDS"] = "1"
    result = PluginSpecHelper.run("ec2_metadata_facts", {} of String => String)
    ENV.delete("KRIKRI_EC2_METADATA_TIMEOUT_SECONDS")

    result["failed"].as_bool.must_equal(true)
    # Real's fetch_url folds whatever escaped urllib into info['msg'] and
    # fails "Failed to retrieve metadata token from AWS: {msg}" with the
    # info dict under `response` (issue #3118): "Request failed: <urlopen
    # error ...>" off EC2 where the token PUT never connects, "HTTP Error
    # N: ..." on a cloud CI runner whose real IMDS rejects the token TTL
    # - the distinction is the environment's, not the plugin's.
    msg = result["msg"].as_s
    msg.must_match(/Failed to retrieve metadata (?:token )?from AWS: (?:Request failed: <urlopen error [^>]+>|HTTP Error \d+)/)
    # the whole fetch_url info dict rides along as `response`
    result["response"]?.nil?.must_equal(false)
    result["response"]["msg"].as_s.must_equal(msg.split(": ", 2)[1])
    result["response"]["url"].as_s.must_include("169.254.169.254")
  end

  it "fails cleanly for an out-of-range metadata_token_ttl_seconds" do
    result = PluginSpecHelper.run("ec2_metadata_facts", {"metadata_token_ttl_seconds" => "0"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("metadata_token_ttl_seconds")
  end
end
