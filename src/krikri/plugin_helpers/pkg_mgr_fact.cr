require "./distribution_facts"

module Krikri
  module PluginHelpers
    # The single implementation of Ansible's `ansible_pkg_mgr` fact
    # collector (ansible/module_utils/facts/system/pkg_mgr.py). Three
    # call sites used to decide the package manager independently, each
    # with its own path table and priority: the facts gatherer,
    # `package:`'s action dispatch (which probed binaries per task), and
    # the dnf/yum action plugin's on-demand fact fetch. On a Debian host
    # with `dnf` installed (vi7.docker's `apt install dnf-plugins-core`
    # task followed by another `package:` task) the first-match probes
    # flipped to dnf while Ansible's Debian-family override kept the fact
    # on apt.
    #
    # Observed behavior of pkg_mgr.py's collect():
    #   - scan PKG_MGRS in order, last existing path wins;
    #   - RedHat family: ignore the scan and call _check_rh_versions()
    #     (ostree -> atomic_container; /usr/bin/dnf or /usr/bin/microdnf
    #     resolved through realpath -> dnf5 or dnf; else unknown);
    #   - Debian family: force apt unless already apt;
    #   - Altlinux: apt becomes apt_rpm and /usr/bin/pkg is ignored;
    #   - an apt result becomes apt_rpm when rpm owns /usr/bin/apt-get.
    module PkgMgrFact
      extend self

      # pkg_mgr.py's PKG_MGRS in its exact order; the collector keeps
      # overwriting, so the LAST existing path wins.
      PKG_MGRS = [
        {path: "/usr/bin/rpm-ostree", name: "atomic_container"},
        {path: "/usr/bin/yum", name: "dnf"},
        {path: "/usr/bin/dnf-3", name: "dnf"},
        {path: "/usr/bin/dnf5", name: "dnf5"},
        {path: "/usr/bin/apt-get", name: "apt"},
        {path: "/usr/bin/zypper", name: "zypper"},
        {path: "/usr/sbin/urpmi", name: "urpmi"},
        {path: "/usr/bin/pacman", name: "pacman"},
        {path: "/bin/opkg", name: "opkg"},
        {path: "/usr/pkg/bin/pkgin", name: "pkgin"},
        {path: "/opt/local/bin/pkgin", name: "pkgin"},
        {path: "/opt/tools/bin/pkgin", name: "pkgin"},
        {path: "/opt/local/bin/port", name: "macports"},
        {path: "/usr/local/bin/brew", name: "homebrew"},
        {path: "/opt/homebrew/bin/brew", name: "homebrew"},
        {path: "/sbin/apk", name: "apk"},
        {path: "/usr/sbin/pkg", name: "pkgng"},
        {path: "/usr/sbin/swlist", name: "swdepot"},
        {path: "/usr/bin/emerge", name: "portage"},
        {path: "/usr/sbin/pkgadd", name: "svr4pkg"},
        {path: "/usr/bin/pkg", name: "pkg5"},
        {path: "/usr/bin/xbps-install", name: "xbps"},
        {path: "/usr/local/sbin/pkg", name: "pkgng"},
        {path: "/usr/bin/swupd", name: "swupd"},
        {path: "/usr/sbin/sorcery", name: "sorcery"},
        {path: "/usr/bin/installp", name: "installp"},
      ]

      # One probe command for callers that run on the target through
      # remote_exec. `fact:` lines are accepted by parse_probe for the
      # unit harnesses that stub the old probe's output.
      def probe_command : String
        paths = PKG_MGRS.map { |pkg| pkg[:path] }
        paths.uniq!
        command_paths = paths.join(" ")
        <<-SH
          if [ -r /etc/os-release ]; then . /etc/os-release
          elif [ -r /usr/lib/os-release ]; then . /usr/lib/os-release
          fi
          echo "id:${ID:-}"
          echo "like:${ID_LIKE:-}"
          [ -e /run/ostree-booted ] && echo "ostree"
          [ -e /usr/bin/dnf ] && echo "dnf_bin:$(readlink -f /usr/bin/dnf 2>/dev/null || readlink /usr/bin/dnf 2>/dev/null || echo /usr/bin/dnf)"
          [ -e /usr/bin/microdnf ] && echo "microdnf_bin:$(readlink -f /usr/bin/microdnf 2>/dev/null || readlink /usr/bin/microdnf 2>/dev/null || echo /usr/bin/microdnf)"
          for p in #{command_paths}; do
            [ -e "$p" ] && echo "path:$p"
          done
          if [ -e /usr/bin/rpm ] && /usr/bin/rpm -q --whatprovides /usr/bin/apt-get >/dev/null 2>&1; then
            echo "apt_rpm"
          fi
          SH
      end

      def parse_probe(output : String) : String
        lines = output.lines.map(&.strip).reject(&.empty?)
        if fact_line = lines.find(&.starts_with?("fact:"))
          fact = fact_line.lchop("fact:")
          return fact unless fact == "probe"
        end

        id = ""
        id_like = ""
        paths = [] of String
        ostree = false
        dnf_bin : String? = nil
        microdnf_bin : String? = nil
        apt_rpm = false
        lines.each do |line|
          if line.starts_with?("id:")
            id = line.lchop("id:")
          elsif line.starts_with?("like:")
            id_like = line.lchop("like:")
          elsif line.starts_with?("path:")
            paths << line.lchop("path:")
          elsif line == "ostree"
            ostree = true
          elsif line.starts_with?("dnf_bin:")
            dnf_bin = line.lchop("dnf_bin:")
          elsif line.starts_with?("microdnf_bin:")
            microdnf_bin = line.lchop("microdnf_bin:")
          elsif line == "apt_rpm"
            apt_rpm = true
          end
        end
        resolve(os_family_for(id, id_like), paths, ostree, dnf_bin, microdnf_bin, apt_rpm)
      end

      # Runs pkg_mgr.py's collector decision directly on this machine
      # (FactsGatherer and the controller-side argspec fallback).
      def detect_host(os_family : String? = nil) : String
        id, id_like = os_release_id_and_like
        family = os_family || os_family_for(id, id_like)
        paths = PKG_MGRS.map { |pkg| pkg[:path] }.select { |path| File.exists?(path) }
        ostree = File.exists?("/run/ostree-booted")
        dnf_bin = File.exists?("/usr/bin/dnf") ? realpath("/usr/bin/dnf") : nil
        microdnf_bin = File.exists?("/usr/bin/microdnf") ? realpath("/usr/bin/microdnf") : nil
        resolve(family, paths, ostree, dnf_bin, microdnf_bin, apt_rpm_flavor?)
      end

      def resolve(os_family : String, paths : Enumerable(String), ostree_booted : Bool,
                  dnf_bin : String?, microdnf_bin : String?, apt_rpm : Bool) : String
        pkg_mgr_name = scan_paths(os_family, paths)
        case os_family
        when "RedHat"
          pkg_mgr_name = check_rh_versions(ostree_booted, dnf_bin, microdnf_bin)
        when "Debian"
          pkg_mgr_name = "apt" unless pkg_mgr_name == "apt"
        when "Altlinux"
          pkg_mgr_name = "apt_rpm" if pkg_mgr_name == "apt"
        end
        pkg_mgr_name = "apt_rpm" if pkg_mgr_name == "apt" && apt_rpm
        pkg_mgr_name
      end

      private def scan_paths(os_family : String, paths : Enumerable(String)) : String
        name = "unknown"
        PKG_MGRS.each do |pkg|
          next if os_family == "Altlinux" && pkg[:path] == "/usr/bin/pkg"
          name = pkg[:name] if paths.includes?(pkg[:path])
        end
        name
      end

      private def check_rh_versions(ostree_booted : Bool, dnf_bin : String?, microdnf_bin : String?) : String
        return "atomic_container" if ostree_booted
        if dnf_bin
          return dnf_bin == "/usr/bin/dnf5" ? "dnf5" : "dnf"
        end
        if microdnf_bin
          return microdnf_bin == "/usr/bin/dnf5" ? "dnf5" : "dnf"
        end
        "unknown"
      end

      # The family mapping FactsGatherer derives from /etc/os-release:
      # the distribution display name first, then ID_LIKE, else the
      # capitalized ID. Only Debian/RedHat/Altlinux change the collector
      # decision, but keeping the same derivation matches every family.
      def os_family_for(id : String, id_like : String) : String
        return "unknown" if id.empty?
        distribution = case id
                       when "ubuntu"    then "Ubuntu"
                       when "debian"    then "Debian"
                       when /centos/    then "CentOS"
                       when /rhel/      then "RedHat"
                       when "fedora"    then "Fedora"
                       when "rocky"     then "Rocky"
                       when "almalinux" then "AlmaLinux"
                       else                  id.capitalize
                       end
        family = DistributionFacts.family_for(distribution)
        if family.nil?
          id_like.split(/\s+/).each do |like|
            family ||= DistributionFacts.family_for(like.capitalize)
          end
        end
        family || distribution
      end

      private def os_release_id_and_like : {String, String}
        ["/etc/os-release", "/usr/lib/os-release"].each do |path|
          next unless File.exists?(path)
          content = File.read(path)
          next if content.strip.empty?
          return id_and_like_from(content)
        end
        {"", ""}
      rescue
        {"", ""}
      end

      private def id_and_like_from(content : String) : {String, String}
        info = {} of String => String
        content.each_line do |line|
          line = line.strip
          next if line.empty? || line.starts_with?("#") || !line.includes?("=")
          key, value = line.split("=", 2)
          info[key] = value.gsub(/^["']|["']$/, "")
        end
        {info["ID"]? || "", info["ID_LIKE"]? || ""}
      end

      private def realpath(path : String) : String
        File.realpath(path)
      rescue
        path
      end

      private def apt_rpm_flavor? : Bool
        return false unless File.exists?("/usr/bin/rpm")
        Process.run("/usr/bin/rpm", ["-q", "--whatprovides", "/usr/bin/apt-get"],
          output: Process::Redirect::Close, error: Process::Redirect::Close).success?
      rescue
        false
      end
    end
  end
end
