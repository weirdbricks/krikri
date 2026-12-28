#!/usr/bin/env python3
"""Bake ansible-core's config DEFINITIONS for krikri's `config` lookup.

Real's `config` lookup resolves any name `ansible-config list` knows (208
global definitions in 2.21.6), each cast through the type its definition
declares (a pathspec option comes back as a list of expanded paths, a
boolean as a real bool, ...). krikri cannot consult an installed
ansible-core at run time (see AGENTS.md), so the definition set, its
declared types, its env-var names and its resolved default values are baked
into `src/krikri/ansible_config_definitions_data.cr` here.

The RESOLVED defaults are taken from the installed ansible's own config
manager (run in a cleared environment and an empty scratch directory),
so `{{ ANSIBLE_HOME ~ "/roles:..." }}`, the REJECT_EXTS-derived list
defaults and every declared type come straight from the release instead of
being re-implemented. The scratch home is written back as `~` so a replay
with a different HOME expands it the way real does.

    python3 scripts/gen_ansible_config_definitions.py
    python3 scripts/gen_ansible_config_definitions.py --check
"""

from __future__ import annotations

import argparse
from collections import ChainMap
import json
import os
import shutil
import sys
import tempfile

TARGET = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                      "src", "krikri", "ansible_config_definitions_data.cr")
PLUGIN_TARGET = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                             "src", "krikri", "ansible_plugin_config_definitions_data.cr")

# The plugin types ansible's `config` lookup accepts plugin_type= for
# (lookup/config.py's plugin_type choices). Only ansible-core's own builtin
# plugins are scanned; a collection plugin's options are not baked.
PLUGIN_TYPES = [
    "become", "cache", "callback", "cliconf", "connection", "httpapi",
    "inventory", "lookup", "netconf", "shell", "vars",
]

# Definitions whose default real resolves per process (a mkdtemp under the
# configured parent); the parent directory is what a replay can honour.
TEMP_PATH_TYPES = {"temppath", "tmppath", "tmp"}

# The parity target (AGENTS.md); the baked table is that release's.
PINNED_ANSIBLE_CORE = "2.21.6"


def crystal_heredoc_escape(text: str) -> str:
    """Make JSON text survive Crystal's <<-JSON heredoc escape processing."""
    return text.replace("\\", "\\\\").replace("#{", "\\#{")


def jsonable(value):
    if value is None or isinstance(value, (bool, int, float, str)):
        return value
    if isinstance(value, (list, tuple)):
        return [jsonable(item) for item in value]
    if isinstance(value, dict):
        return {str(key): jsonable(item) for key, item in value.items()}
    return str(value)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true",
                        help="exit 1 when the tracked data file differs from a fresh render")
    args = parser.parse_args()

    # Run in a cleared environment and an empty directory, BEFORE ansible's
    # constants module is imported (its defaults are computed at import time).
    # Config definitions read the environment far beyond ANSIBLE_* names (plain
    # EDITOR and PAGER, issue #3524; NO_COLOR, HOME, TMPDIR, LANG, TERM, ...),
    # so clearing all of it beats a growing list of names. The empty ansible.cfg
    # stops any machine config (./ansible.cfg, ~/.ansible.cfg, /etc) being read.
    os.environ.clear()
    gen_home = tempfile.mkdtemp(prefix="krikri-configgen-")
    os.environ["HOME"] = gen_home
    os.chdir(gen_home)
    empty_cfg = os.path.join(gen_home, "ansible.cfg")
    open(empty_cfg, "w").close()
    os.environ["ANSIBLE_CONFIG"] = empty_cfg

    import ansible  # noqa: E402 - see the environment pin above
    import yaml  # noqa: E402
    from ansible import constants as C  # noqa: E402

    # The interpreter picks its ansible-core at startup from its site
    # directories (HOME decides the user site-packages), before this code runs.
    # Refuse any other release rather than bake its defaults under this name.
    if ansible.__version__ != PINNED_ANSIBLE_CORE:
        sys.exit(f"ansible-core {ansible.__version__} is imported, not the pinned "
                 f"{PINNED_ANSIBLE_CORE}; run with the pinned install's python")

    ansible_dir = os.path.dirname(os.path.abspath(ansible.__file__))
    base_yml = os.path.join(ansible_dir, "config", "base.yml")

    with open(base_yml, encoding="utf-8") as handle:
        raw_definitions = yaml.safe_load(handle)

    def scrub(value):
        if isinstance(value, str):
            return value.replace(gen_home, "~")
        if isinstance(value, list):
            return [scrub(item) for item in value]
        if isinstance(value, dict):
            return {key: scrub(item) for key, item in value.items()}
        return value

    defs = {}
    for name in sorted(raw_definitions):
        raw = raw_definitions[name]
        declared_type = raw.get("type")
        if "env" in raw:
            env_names = [entry["name"] for entry in (raw.get("env") or [])]
            env = env_names
        else:
            env = ["ANSIBLE_" + name.upper()]
        try:
            # The same variables real's own config lookup passes: the
            # templated defaults (`{{ ANSIBLE_HOME ~ "/roles:..." }}`) render
            # against ansible's constants, and the declared type is applied.
            value, _origin = C.config.get_config_value_and_origin(
                name, variables=ChainMap({}, vars(C)))
        except Exception:
            value = raw.get("default")
        value = jsonable(value)
        if declared_type and declared_type.lower() in TEMP_PATH_TYPES and isinstance(value, str):
            value = os.path.dirname(value)
        defs[name] = {"type": declared_type, "env": env, "default": scrub(value)}

    # Plugin-scoped definitions: ConfigManager registers a plugin's options
    # only once its class has been loaded, and the `config` lookup does that
    # load before asking (lookup/config.py's loader.get(pname)). Load every
    # ansible-core builtin plugin class here and capture the resulting
    # definition map, with the same resolved defaults/env/type as base.yml.
    import glob  # noqa: E402
    import ansible.plugins.loader as plugin_loader  # noqa: E402

    plugin_defs = {}
    plugin_files_root = os.path.join(ansible_dir, "plugins")
    for plugin_type in PLUGIN_TYPES:
        loader = getattr(plugin_loader, f"{plugin_type}_loader")
        type_defs = {}
        plugin_dir = os.path.join(plugin_files_root, plugin_type)
        for plugin_path in sorted(glob.glob(os.path.join(plugin_dir, "*.py"))):
            name = os.path.basename(plugin_path)[:-3]
            if name in ("__init__", "base"):
                continue
            try:
                if loader.get(name, class_only=True) is None:
                    continue
            except Exception:
                continue
            raw_plugin_defs = C.config.get_configuration_definitions(plugin_type, name)
            captured = {}
            for option_name in sorted(raw_plugin_defs):
                raw = raw_plugin_defs[option_name]
                declared_type = raw.get("type")
                env = [entry["name"] for entry in (raw.get("env") or []) if entry.get("name")]
                vars_ = [entry["name"] for entry in (raw.get("vars") or []) if entry.get("name")]
                try:
                    value, _origin = C.config.get_config_value_and_origin(
                        option_name, plugin_type=plugin_type, plugin_name=name,
                        variables=ChainMap({}, vars(C)))
                except Exception:
                    value = raw.get("default")
                value = jsonable(value)
                if declared_type and declared_type.lower() in TEMP_PATH_TYPES and isinstance(value, str):
                    value = os.path.dirname(value)
                captured[option_name] = {
                    "type": declared_type,
                    "env": env,
                    "vars": vars_,
                    "default": scrub(value),
                }
            if captured:
                type_defs[name] = captured
        if type_defs:
            plugin_defs[plugin_type] = type_defs

    shutil.rmtree(gen_home, ignore_errors=True)

    data = crystal_heredoc_escape(json.dumps(defs, indent=2, sort_keys=True))
    # Crystal's `<<-JSON` strips the closing delimiter's indent (4) from
    # every content line; the payload sits one level deeper so ameba's
    # Style/HeredocIndent is satisfied (JSON tolerates the leading spaces).
    data = "\n".join("      " + line for line in data.splitlines())
    header = f"""require "json"

module Krikri
  # The ansible-core {ansible.__version__} config DEFINITION set: every global
  # name ansible-config knows, its declared type, the env vars it reads and
  # its resolved default value. Real's `config` lookup resolves any of these
  # and casts the value through the declared type; krikri has no ansible-core
  # at run time (see AGENTS.md), so the table is baked here.
  #
  # Generated by scripts/gen_ansible_config_definitions.py - do not hand-edit;
  # run it after a target ansible-core bump (--check verifies this file).
  # Defaults came from that release's own config manager under a scratch
  # HOME, written back as `~` so a replay's HOME expands the way real does.
  module AnsibleConfigDefinitions
    DATA_JSON = <<-JSON
"""
    footer = """
      JSON

    TABLE = JSON.parse(DATA_JSON).as_h
  end
end
"""
    rendered = header + data + footer

    plugin_data = crystal_heredoc_escape(json.dumps(plugin_defs, indent=2, sort_keys=True))
    plugin_data = "\n".join("      " + line for line in plugin_data.splitlines())
    plugin_header = f"""require "json"

module Krikri
  # The ansible-core {ansible.__version__} PLUGIN-SCOPED config definitions:
  # for each builtin plugin type and name (lookup/config.py's plugin_type
  # choices), every option its plugin class declares, with the declared type,
  # env-var and variable names it reads and its resolved default value.
  # Real's `config` lookup with plugin_type=/plugin_name= resolves these the
  # same way it resolves global base.yml entries; krikri cannot load an
  # ansible-core plugin at run time, so the table is baked here.
  #
  # Generated by scripts/gen_ansible_config_definitions.py - do not hand-edit;
  # run it after a target ansible-core bump (--check verifies this file).
  # Defaults came from that release's own config manager under a scratch
  # HOME, written back as `~` so a replay's HOME expands the way real does.
  module AnsiblePluginConfigDefinitions
    DATA_JSON = <<-JSON
"""
    plugin_footer = """
      JSON

    TABLE = JSON.parse(DATA_JSON).as_h
  end
end
"""
    plugin_rendered = plugin_header + plugin_data + plugin_footer

    if args.check:
        for target, expected in ((TARGET, rendered), (PLUGIN_TARGET, plugin_rendered)):
            try:
                with open(target, encoding="utf-8") as handle:
                    current = handle.read()
            except FileNotFoundError:
                current = ""
            if current != expected:
                print(f"{target} is stale; run scripts/gen_ansible_config_definitions.py", file=sys.stderr)
                return 1
        return 0

    with open(TARGET, "w", encoding="utf-8") as handle:
        handle.write(rendered)
    with open(PLUGIN_TARGET, "w", encoding="utf-8") as handle:
        handle.write(plugin_rendered)
    print(f"wrote {TARGET} ({len(defs)} definitions)")
    print(f"wrote {PLUGIN_TARGET} ({sum(len(v) for v in plugin_defs.values())} plugin option sets)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
