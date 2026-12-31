#!/usr/bin/env python3
"""Generates the cores of all osh_*_pipe.vhd and the two wrappers of every osh_*_core.vhd.

  osh_<area>_<name>_core.vhd   only for modules with a _pipe entity: complete pipelines, voted at the output
  osh_<area>_<name>.vhd        plain ports, Tmr_g = "NONE" or "LOCAL"
  osh_<area>_<name>_dtmr.vhd   ports with suffix _0/_1/_2, distributed TMR

A _pipe entity is a pipeline without protection and with plain ports. Its core contains one pipeline per copy of
the registers. There are no voters inside the pipelines, so the registers can be packed into DSP blocks.

The core entity is the only source of the wrappers: ports of type tmr_sl_t/tmr_slv_t get one port per copy, all
other ports (clocks) are shared. Default values of the copied ports are only used for the plain wrapper. The
_dtmr wrapper has none, so that a forgotten copy is a compile error.

Usage: gen_wrappers.py [--check] [core files or folders]     (default: ../src)
  --check   write nothing, fail if a generated file is missing or out of date (for CI)
"""
import argparse
import pathlib
import re
import sys

LINE = "-" * 99
RANGE = "Tmr_g'range"


def strip_comment(line):
    in_string = False
    for i, char in enumerate(line):
        if char == '"':
            in_string = not in_string
        elif not in_string and line.startswith("--", i):
            return line[:i]
    return line


def section(text, keyword):
    """Content of generic (...) or port (...) without comments."""
    match = re.search(rf"\b{keyword}\s*\(", text)
    if not match:
        return ""
    depth, start = 1, match.end()
    for i in range(start, len(text)):
        depth += {"(": 1, ")": -1}.get(text[i], 0)
        if depth == 0:
            return text[start:i]
    raise ValueError(f"unbalanced {keyword}")


def split_items(text):
    return [" ".join(item.split()) for item in text.split(";") if item.strip()]


def unwrap_others(value):
    """(others => X) -> X"""
    match = re.fullmatch(r"\(others => (.*)\)", value)
    if not match:
        raise ValueError(f"default of a tmr port must be (others => ...): {value}")
    return match.group(1)


def parse_core(path):
    raw = path.read_text(encoding="utf-8")
    code = "\n".join(strip_comment(line) for line in raw.splitlines())
    match = re.search(r"\bentity\s+(\w+)_core\s+is(.*?)\bend entity\b", code, re.S)
    if not match:
        raise ValueError(f"{path}: no entity *_core")
    name, body = match.groups()
    generics = []
    for item in split_items(section(body, "generic")):
        gname, gtype, _, gdef = re.fullmatch(r"(\w+) ?: ?(.*?)( ?:= ?(.*))?", item).groups()
        generics.append((gname, gtype, gdef))
    ports = []
    for item in split_items(section(body, "port")):
        pname, pdir, ptype, _, pdef = re.fullmatch(r"(\w+) ?: ?(in|out|inout) (.*?)( ?:= ?(.*))?", item).groups()
        copies = True
        if ptype == f"tmr_sl_t({RANGE})":
            ptype = "std_logic"
        elif ptype.startswith(f"tmr_slv_t({RANGE})"):
            ptype = "std_logic_vector" + ptype[len(f"tmr_slv_t({RANGE})"):]
        elif ptype == "std_logic":
            copies = False
        else:
            raise ValueError(f"{path}: port {pname} has unsupported type {ptype}")
        if pdef is not None and copies:
            pdef = unwrap_others(pdef)
        ports.append((pname, pdir, ptype, pdef, copies))
    header = [line for line in raw.split("library ieee", 1)[0].splitlines() if "Copyright" in line or "Authors" in line]
    uses = re.findall(r"^\s*use work\.\w+\.all;", raw.split("\nentity", 1)[0], re.M)
    return name, generics, ports, header, [u.strip() for u in uses]


def declare(items, indent=8):
    """items: (name, type, default) or a comment string"""
    width = max(len(i[0]) for i in items if not isinstance(i, str))
    last = max(k for k, i in enumerate(items) if not isinstance(i, str))
    type_width = max((len(i[1]) for i in items if not isinstance(i, str) and i[2] is not None), default=0)
    lines = []
    for k, item in enumerate(items):
        if isinstance(item, str):
            lines.append(" " * indent + "-- " + item)
            continue
        name, typ, default = item
        text = f"{name:<{width}} : {typ}"
        if default is not None:
            text = f"{name:<{width}} : {typ:<{type_width}} := {default}"
        lines.append(" " * indent + text + ("" if k == last else ";"))
    return "\n".join(lines)


def assign(pairs):
    """Concurrent assignments with aligned arrows."""
    width = max((len(target) for target, _ in pairs), default=0)
    return [f"    {target:<{width}} <= {source};" for target, source in pairs]


def associate(pairs, indent=12):
    width = max(len(formal) for formal, _ in pairs)
    return ",\n".join(" " * indent + f"{formal:<{width}} => {actual}" for formal, actual in pairs)


def parse_pipe(path):
    """Generics and ports with their VHDL types and defaults, header and packages of a _pipe entity."""
    raw = path.read_text(encoding="utf-8")
    code = "\n".join(strip_comment(line) for line in raw.splitlines())
    match = re.search(r"\bentity\s+(\w+)_pipe\s+is(.*?)\bend entity\b", code, re.S)
    if not match:
        raise ValueError(f"{path}: no entity *_pipe")
    name, body = match.groups()
    generics = [re.fullmatch(r"(\w+) ?: ?(.*?)(?: ?:= ?(.*))?", i).groups() for i in split_items(section(body, "generic"))]
    ports = [re.fullmatch(r"(\w+) ?: ?(in|out) (.*?)(?: ?:= ?(.*))?", i).groups() for i in split_items(section(body, "port"))]
    header = [line for line in raw.split("library ieee", 1)[0].splitlines() if "Copyright" in line or "Authors" in line]
    uses = re.findall(r"^\s*use work\.\w+\.all;", raw.split(f"\nentity {name}_pipe", 1)[0], re.M)
    return name, generics, ports, header, list(dict.fromkeys(u.strip() for u in uses))


def pipe_core(path):
    """Core of a _pipe entity: one pipeline per copy of the registers, voted at the output"""
    name, generics, ports, header, uses = parse_pipe(path)
    items, signals, voted, portmap, votes, outputs = [], [], [], [], [], []
    for port, direction, typ, default in ports:
        if port == "Clk" or port.endswith("_Clk"):
            items.append((port, f"{direction:<6}{typ}", default))
            portmap.append((port, port))
            continue
        array = "tmr_sl_t({0})" if typ == "std_logic" else typ.replace("std_logic_vector", "tmr_slv_t({0})", 1)
        items.append((port, f"{direction:<6}{array.format(RANGE)}", None if default is None else f"(others => {default})"))
        if direction == "in":
            portmap.append((port, f"{port}(Src_c)"))
        else:
            signals.append((f"Pipe_{port}", array.format("0 to RegCopies_c - 1")))
            voted.append((f"{port}_Vote", array.format(RANGE)))
            portmap.append((port, f"Pipe_{port}(i)"))
            votes.append((f"{port}_Vote(copy)", f"tmrVote(Pipe_{port}, Bypass(copy))"))
            outputs.append((f"{port}(copy)", f"{port}_Vote(copy)"))
    for package in ("math", "attribute", "tmr"):
        use = f"use work.osh_base_pkg_{package}.all;"
        if use not in uses:
            uses = uses + [use]
    width = max(len(signal) for signal, _ in signals)
    gens = [*generics, ("Tmr_g", "tmr_mode_t", "TmrNone_c")]
    out = [LINE, *header, *([LINE] if header else []), "-- Description", LINE,
           f"-- Core with selectable TMR around {name}_pipe.",
           "-- There is one complete pipeline per copy of the registers (also for local TMR), voted at the output.", "--",
           "-- Generated by tools/gen_wrappers.py - do not edit.", "",
           "library ieee;", "    use ieee.std_logic_1164.all;", "    use ieee.numeric_std.all;", "",
           "library work;", *("    " + u for u in uses), "",
           f"entity {name}_core is", "    generic (", declare(gens), "    );", "    port (", declare(items), "    );",
           "end entity;", "", f"architecture rtl of {name}_core is", "",
           "    -- *** TMR ***",
           "    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);",
           "    constant Keep_c      : boolean  := RegCopies_c > 1;",
           "    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);",
           "",
           "    -- Outputs of the pipelines",
           *(f"    signal {signal:<{width}} : {typ};" for signal, typ in signals), "",
           "    -- Voted outputs",
           *(f"    signal {signal:<{width}} : {typ};" for signal, typ in voted), "",
           "    -- Synthesis attributes - keep the voted values apart (no effect without TMR)",
           *(f"    attribute dont_touch of {signal:<{width}} : signal is Keep_c;" for signal, _ in voted),
           *(f"    attribute syn_keep of {signal:<{width}}   : signal is KeepInt_c;" for signal, _ in voted), "",
           "    -- Always '0', keeps the voters of the copies apart",
           "    signal Bypass : tmr_sl_t(Tmr_g'range);", "",
           "begin", "",
           "    assert tmrModeValid(Tmr_g)",
           f'        report "{name}_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"',
           "        severity failure;", "",
           "    i_bypass : entity work.osh_base_private_tmr_bypass",
           "        generic map (", associate([("Tmr_g", "Tmr_g")]), "        )",
           "        port map (", associate([("Bypass", "Bypass")]), "        );", "",
           "    g_pipe : for i in 0 to RegCopies_c - 1 generate",
           "        -- Copy of the logic that feeds this pipeline",
           "        constant Src_c : natural := i mod Tmr_g'length;", "",
           "        -- Synthesis attributes - keep the pipelines apart. The attributes are on the instance and not on the",
           "        -- registers, because registers with dont_touch are not packed into DSP blocks.",
           "        attribute dont_touch of i_pipe     : label is Keep_c;",
           '        attribute keep_hierarchy of i_pipe : label is choose(Keep_c, "yes", "no");',
           "    begin", "",
           f"        i_pipe : entity work.{name}_pipe"]
    if generics:
        out += ["            generic map (", associate([(g[0], g[0]) for g in generics], 16), "            )"]
    out += ["            port map (", associate(portmap, 16), "            );", "", "    end generate;", "",
            "    g_copy : for copy in Tmr_g'range generate", "",
            *("    " + line for line in assign(votes)), "", *("    " + line for line in assign(outputs)), "",
            "    end generate;", "", "end architecture;", ""]
    return f"{name}_core", "\n".join(out)


def wrapper(core, dtmr):
    name, generics, ports, header, uses = core
    entity = name + ("_dtmr" if dtmr else "")
    has_ram_tmr = any(g[0] == "RamTmr_g" for g in generics)
    hidden = {"Tmr_g"} if dtmr else {"Tmr_g", "RamTmr_g"}
    gens = [g for g in generics if g[0] not in hidden]
    if not dtmr:
        gens.append(("Tmr_g", "string", '"NONE"'))

    direction = {"in": "in    ", "out": "out   ", "inout": "inout "}
    if dtmr:
        items = ["Shared"] + [(p, direction[d] + t, v) for p, d, t, v, c in ports if not c]
        for i in range(3):
            items.append(f"Copy {i}")
            items += [(f"{p}_{i}", direction[d] + t, None) for p, d, t, _, c in ports if c]
        # The copies are collected in arrays instead of being associated one by one in the port map: GHDL 4.1
        # crashes for individually associated elements of zero width (e.g. byte enables of a narrow RAM).
        # Bidirectional ports (single bits) cannot be connected through signals.
        portmap = []
        for p, d, t, _, c in ports:
            if d != "inout":
                portmap.append((p, p))
            elif c and t == "std_logic":
                portmap += [(f"{p}({i})", f"{p}_{i}") for i in range(3)]
            else:
                raise ValueError(f"{name}: inout port {p} must be a tmr_sl_t")
        copied = [(p, d, t) for p, d, t, _, c in ports if c and d != "inout"]
        width = max(len(p) for p, *_ in copied)
        array = {"std_logic": "tmr_sl_t(0 to 2)"}
        signals = [f"    signal {p:<{width}} : {array.get(t) or t.replace('std_logic_vector', 'tmr_slv_t(0 to 2)', 1)};"
                   for p, _, t in copied]
        collect = assign([(f"{p}({i})", f"{p}_{i}") for p, d, _ in copied if d == "in" for i in range(3)])
        distribute = assign([(f"{p}_{i}", f"{p}({i})") for p, d, _ in copied if d == "out" for i in range(3)])
        mode = "TmrDistributed_c"
        text = [
            f"-- Wrapper around {name}_core with distributed TMR and one set of ports per copy (_0/_1/_2).",
            "-- The inputs have no default values on purpose: a copy that is not connected would go unnoticed.",
        ]
    else:
        items = [(p, direction[d] + t, v) for p, d, t, v, _ in ports]
        portmap = [(f"{p}(0)" if c else p, p) for p, *_, c in ports]
        mode = "toTmrMode(Tmr_g)"
        text = [
            f"-- Wrapper around {name}_core with plain ports.",
            f'-- Tmr_g: "NONE" or "LOCAL". For distributed TMR, use {name}_dtmr.',
        ]

    genmap = [(g[0], g[0]) for g in gens if g[0] != "Tmr_g"] + [("Tmr_g", mode)]
    genmap.sort(key=lambda pair: [g[0] for g in generics].index(pair[0]))
    for use in ("use work.osh_base_pkg_string.all;", "use work.osh_base_pkg_tmr.all;"):
        if use not in uses:
            uses = uses + [use]
    ieee = ["    use ieee.std_logic_1164.all;", "    use ieee.numeric_std.all;"]

    out = [LINE, *(header or []), *([LINE] if header else []), "-- Description", LINE, *text, "--",
           "-- Generated by tools/gen_wrappers.py - do not edit.", "",
           "library ieee;", *ieee, "", "library work;", *("    " + u for u in uses), "",
           f"entity {entity} is"]
    if gens:
        out += ["    generic (", declare(gens), "    );"]
    out += ["    port (", declare(items), "    );", "end entity;", "", f"architecture rtl of {entity} is", ""]
    if dtmr:
        out += ["    -- One element per copy", *signals, ""]
    out += ["begin", ""]
    if dtmr:
        out += [*collect, ""]
    if not dtmr:
        out += ['    assert compareNoCase(Tmr_g, "NONE") or compareNoCase(Tmr_g, "LOCAL")',
                f'        report "{entity} - Tmr_g must be NONE or LOCAL (DISTRIBUTED: use {name}_dtmr). Got: " & Tmr_g',
                "        severity failure;", ""]
    out += [f"    i_core : entity work.{name}_core", "        generic map (", associate(genmap), "        )",
            "        port map (", associate(portmap), "        );", ""]
    if dtmr and distribute:
        out += [*distribute, ""]
    out += ["end architecture;", ""]
    return entity, "\n".join(out)


def find_cores(paths):
    """All cores in the given files and folders, without the private ones (they have no wrappers)."""
    cores = []
    for path in paths:
        cores += sorted(path.rglob("osh_*_core.vhd")) if path.is_dir() else [path]
    return [path for path in cores if "_private_" not in path.name]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("paths", nargs="*", type=pathlib.Path,
                        default=[pathlib.Path(__file__).resolve().parent.parent / "src"])
    args = parser.parse_args()
    stale = []

    def update(path, entity, text):
        target = path.with_name(entity + ".vhd")
        if target.exists() and target.read_text(encoding="utf-8") == text:
            return
        stale.append(target.name)
        if not args.check:
            target.write_text(text, encoding="utf-8")

    pipes = [pipe for path in args.paths for pipe in (sorted(path.rglob("osh_*_pipe.vhd")) if path.is_dir() else [])]
    for path in pipes:
        update(path, *pipe_core(path))
    cores = find_cores(args.paths)
    for path in cores:
        core = parse_core(path)
        for dtmr in (False, True):
            update(path, *wrapper(core, dtmr))
    verb = "out of date" if args.check else "written"
    print(f"{len(pipes)} pipelines, {len(cores)} cores, {len(stale)} files {verb}")
    if args.check and stale:
        print("\n".join(stale))
        sys.exit(1)


if __name__ == "__main__":
    main()
