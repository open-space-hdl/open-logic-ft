# ---------------------------------------------------------------------------------------------------
# Adapters to run the testbenches of the olo entities on the osh modules
# ---------------------------------------------------------------------------------------------------
# For every olo entity that has an osh module (src/<area>/vhdl/osh_*_core.vhd), an entity with the name and the
# interface of the olo entity is generated, which instantiates a wrapper of the osh module. The generated files are
# compiled instead of the olo entities, so all testbenches run on the osh modules without any change.
#
# Modes:
#   NONE, LOCAL    plain wrapper with this value of Tmr_g
#   DISTRIBUTED    _dtmr wrapper: the inputs drive all copies, the outputs of the copies are compared in every time step
#   SINGLE_RAM     as DISTRIBUTED, but with one RAM for all copies (RamTmr_g = false)

# ---------------------------------------------------------------------------------------------------
# Imports
# ---------------------------------------------------------------------------------------------------
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.append(str(ROOT / "tools"))
from gen_wrappers import associate, find_cores, parse_core

# ---------------------------------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------------------------------
MODES = ["NONE", "LOCAL", "DISTRIBUTED", "SINGLE_RAM"]

COMPARE = """    p_check_{port} : postponed process (all) is
    begin
        assert {port}_0 = {port}_1 and {port}_0 = {port}_2
            report "{entity}: the copies of {port} differ"
            severity failure;
    end process;
"""

# ---------------------------------------------------------------------------------------------------
# Functionality
# ---------------------------------------------------------------------------------------------------
def plain_adapter(name, generics, ports, mode):
    """
    Instance of the plain wrapper: the interface is the same
    """
    genmap = [(g, g) for g in generics] + [("Tmr_g", f'"{mode}"')]
    portmap = [(port[0], port[0]) for port in ports]
    return [], [f"    i_osh : entity work.{name}", "        generic map (", associate(genmap), "        )",
                "        port map (", associate(portmap), "        );"]

def dtmr_adapter(name, generics, ports, mode, has_ram):
    """
    Instance of the _dtmr wrapper: the inputs drive all copies, the outputs of all copies must be equal
    """
    signals, checks, portmap = [], [], []
    for port, direction, vhdl_type, _, copied in ports:
        if not copied:
            portmap.append((port, port))
        elif direction == "out":
            signals += [f"    signal {port}_{i} : {vhdl_type};" for i in range(3)]
            checks += [f"    {port} <= {port}_0;", COMPARE.format(port=port, entity=name)]
            portmap += [(f"{port}_{i}", f"{port}_{i}") for i in range(3)]
        else:
            portmap += [(f"{port}_{i}", port) for i in range(3)]
    genmap = [(g, g) for g in generics]
    if has_ram:
        genmap.append(("RamTmr_g", "false" if mode == "SINGLE_RAM" else "true"))
    body = [f"    i_osh : entity work.{name}_dtmr"]
    if genmap:
        body += ["        generic map (", associate(genmap), "        )"]
    return signals, body + ["        port map (", associate(portmap), "        );", ""] + checks

def replace_sources(files, mode, out_dir):
    """
    Generate the adapters and replace the olo entities
    :param files: Paths of all source files
    :param mode: One of MODES
    :param out_dir: Directory for the generated files
    :return: Paths of all source files, with the adapters instead of the olo entities that have an osh module
    """
    out_dir = Path(out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    adapters = {}
    for core in find_cores([ROOT / "src"]):
        name, generics, ports, _, _ = parse_core(core)
        olo_file = f"{name.replace('osh_', 'olo_', 1)}.vhd"
        source = core.with_name(olo_file).read_text(encoding="utf-8")
        # Packages, libraries and the entity are kept, so the interface is exactly the one of the olo entity
        declaration, _ = re.split(r"(?m)^architecture ", source, maxsplit=1)
        has_ram = any(g[0] == "RamTmr_g" for g in generics)
        names = [g[0] for g in generics if g[0] not in ("Tmr_g", "RamTmr_g")]
        if mode in ("NONE", "LOCAL"):
            signals, body = plain_adapter(name, names, ports, mode)
        else:
            signals, body = dtmr_adapter(name, names, ports, mode, has_ram)
        text = "\n".join([declaration + f"architecture osh of {name.replace('osh_', 'olo_', 1)} is", *signals, "begin", "",
                          *body, "", "end architecture;", ""])
        target = out_dir / olo_file
        if not target.exists() or target.read_text(encoding="utf-8") != text:
            target.write_text(text, encoding="utf-8")
        adapters[olo_file] = str(target)
    return [adapters.get(Path(f).name, f) for f in files]
