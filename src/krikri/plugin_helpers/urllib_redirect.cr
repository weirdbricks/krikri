require "./python_lib_gate"

module Krikri
  module PluginHelpers
    # urllib's HTTPRedirectHandler followed-redirect set, shared by every
    # helper that mirrors fetch_url's urllib hops (HTTPDownload for
    # get_url/unarchive/deb822_repository/apt deb/rpm URLs, and apt_key's
    # manual curl hop loop).
    #
    # Ansible's fetch_url runs with follow_redirects='urllib2', so the
    # followed codes are whatever that target Python's stdlib registers:
    # 301/302/303/307 on every version, plus 308 once Python 3.11 added
    # HTTPRedirectHandler.http_error_308. ansible's urls.py only installs
    # its <=3.10 shim when that attribute is missing, and the shim still
    # delegates to redirect_request, which on those versions refuses 308 -
    # so on <=3.10 a 308 (Location or not) raises HTTPError instead.
    module UrllibRedirect
      FOLLOWED_CODES = {301, 302, 303, 307}
      HTTP_308_SINCE = {3, 11}

      def self.follows_code?(status_code : Int32, follows_308 : Bool) : Bool
        FOLLOWED_CODES.includes?(status_code) || (follows_308 && status_code == 308)
      end

      # nil (no interpreter to probe) keeps the modern stdlib's set.
      def self.follows_308_for(vars : Hash(String, JSON::Any)?) : Bool
        version = Krikri.target_python_version(vars)
        version.nil? || version >= HTTP_308_SINCE
      end
    end
  end
end
