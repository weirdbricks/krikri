require "./python_repr"

module Krikri
  # ansible-core's role-not-found message - "The role '<name>' was not
  # found in: <search list>" - assembled in exactly ONE place, shared by
  # every krikri emitter: krikri-playbook's role loader (a play's roles:
  # entry, a meta/main.yml dependency, the runtime include_role:), its
  # parse-time import_role: existence check, and krikri-lint's
  # syntax-check rule. The wording was fixed three separate times at
  # three separate call sites (2e000ec8d, afae0dc9d, e059476d2) before
  # this existed; krikri-lint still reported the list without ansible's
  # collection prefix, so the text and the list it names now live here.
  # The name itself is formatted with Python's repr (role/definition.py
  # raises `f"The role {role_name!r} was not found in: ..."`), so a name
  # that holds a quote or a backslash is re-quoted/escaped like real's
  # (issue #2837).
  #
  # RoleDefinition._load_role_path builds the list as the playbook
  # basedir's own roles/ subtree first, then the configured roles_path,
  # then the playbook basedir itself (live-verified vs 2.21.6:
  # "/work/roles:/root/.ansible/roles:/usr/share/ansible/roles:
  #  /etc/ansible/roles:/work"). A meta/main.yml DEPENDENCY is loaded
  # through the collection-aware loader instead, which inserts the
  # declaring role's parent directory before the basedir and prefixes the
  # list with the collection that ships the declaring role, then
  # "ansible.legacy" (see #2417's own corpus cases for both shapes).
  module RoleNotFoundMessage
    extend self

    # A meta/main.yml DEPENDENCY's list always leads with this (ahead of it
    # sits the declaring role's own collection, when it has one): ansible
    # loads dependencies through the collection-aware loader, which names
    # the "ansible.legacy" collection even when nothing else is declared.
    DEPENDENCY_PREFIX = "ansible.legacy:"

    LEGACY_COLLECTION = "ansible.legacy"

    # `roles_paths` is the effective roles_path list for the RUN - the
    # resolved ANSIBLE_ROLES_PATH / ansible.cfg value with ansible's
    # defaults behind it for krikri-playbook, ansible-lint's own
    # project-scoped list for krikri-lint. Only that middle section
    # differs between callers; the surrounding search roots, the
    # collection prefix and the wording are ansible's, not the caller's.
    def text(name : String, playbook_dir : String, roles_paths : Array(String),
             collections : Array(String) = [] of String,
             dependency_declaring_dir : String? = nil,
             default_collection : String? = nil) : String
      basedir = File.expand_path(playbook_dir)
      paths = [File.join(basedir, "roles")]
      paths.concat(roles_paths)
      declaring_parent = dependency_declaring_dir.try { |dir| File.dirname(File.expand_path(dir)) }
      paths << declaring_parent if declaring_parent
      paths << basedir
      "The role #{PythonRepr.string(name)} was not found in: #{prefix(collections, dependency_declaring_dir, default_collection)}#{paths.join(":")}"
    end

    # ansible-core reports the collection list the loading RoleDefinition
    # carries as a prefix in front of the search paths. Every load other
    # than a meta/main.yml dependency carries the play's `collections:`
    # names - or, inside a role, that role's own meta/main.yml ones, since
    # roles never inherit the play's - plus "ansible.legacy"; with nothing
    # declared there is no prefix at all (live-verified vs 2.21.6, and
    # against ansible-lint 25.2.1's own syntax-check, which parses this
    # very message: a play with `collections: [community.general]` reports
    # "community.general:ansible.legacy:<paths>").
    private def prefix(collections : Array(String), dependency_declaring_dir : String?,
                       default_collection : String?) : String
      if declaring_dir = dependency_declaring_dir
        # RoleMetadata._load_dependencies prepends owner._role_collection to
        # the dependency search list and always appends "ansible.legacy"
        # (live-verified vs 2.21.6: a role under
        # ansible_collections/verify/testcol/roles/ reports
        # "verify.testcol:ansible.legacy:<paths>", one under roles/ reports
        # "ansible.legacy:<paths>"). The declaring role's own meta/main.yml
        # `collections:` never reach it - ansible loads dependencies BEFORE
        # it applies them - and neither does the play's, which a dependency
        # role's RoleInclude does not inherit.
        if owner = owner_collection(declaring_dir)
          return "#{owner}:#{DEPENDENCY_PREFIX}"
        end
        return DEPENDENCY_PREFIX
      end
      # AnsibleCollectionConfig.default_collection heads the play's own
      # list (collectionsearch.py's _ensure_default_collection), which is
      # how a play loaded from a collection playbook reports
      # "ns.col:ansible.legacy:<paths>". ansible.legacy closes the list
      # only when the list is non-empty and does not already name it or
      # ansible.builtin.
      list = collections
      if default_collection && !collections.includes?(default_collection)
        list = [default_collection] + collections
      end
      return "" if list.empty?
      return "#{list.join(":")}:" if list.includes?("ansible.builtin") || list.includes?("ansible.legacy")
      "#{list.join(":")}:#{LEGACY_COLLECTION}:"
    end

    # The collection shipping the role at `role_dir` - "namespace.name" for
    # a role under `ansible_collections/<namespace>/<name>/roles/<role>`,
    # nil for a role anywhere else (ansible's Role._role_collection is set
    # only for a collection-hosted role).
    private def owner_collection(role_dir : String) : String?
      segments = File.expand_path(role_dir).split(File::SEPARATOR)
      marker = segments.rindex("ansible_collections") || return nil
      return nil unless segments[marker + 3]? == "roles" && segments.size > marker + 4
      "#{segments[marker + 1]}.#{segments[marker + 2]}"
    end
  end
end
