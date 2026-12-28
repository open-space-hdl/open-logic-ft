# ---------------------------------------------------------------------------------------------------
# Adapters to run the testbenches with every TMR mode
# ---------------------------------------------------------------------------------------------------
# The testbenches instantiate the wrappers with plain ports (osh_<area>_<name>). For the modes below, these wrappers are
# replaced by generated files with the same entity, so all testbenches run in every mode without any change:
#
#   NONE           nothing is replaced
#   LOCAL          the same wrapper, but the default of Tmr_g is "LOCAL"
#   DISTRIBUTED    _dtmr wrapper: the inputs drive all copies, the outputs of the copies are compared in every time step
#   SINGLE_RAM     as DISTRIBUTED, but with one RAM for all copies (RamTmr_g = false)
#
# Private cores have no wrappers in the sources. For those with a testbench, the wrappers are generated here.

# ---------------------------------------------------------------------------------------------------
# Imports
# ---------------------------------------------------------------------------------------------------
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.append(str(ROOT / "tools"))
from gen_wrappers import associate, find_cores, parse_core, wrapper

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
def local_adapter(source):
    """
    Plain wrapper with local TMR as default
    """
    text, count = re.subn(r'(?m)^(\s+Tmr_g\s*: string\s*:= )"NONE"', r'\1"LOCAL"', source)
    assert count == 1
    return text

def dtmr_adapter(source, name, generics, ports, mode):
    """
    Entity of the plain wrapper with an instance of the _dtmr wrapper: the inputs drive all copies, the outputs of all
    copies must be equal
    """
    declaration, _ = re.split(r"(?m)^architecture ", source, maxsplit=1)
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
    genmap = [(g[0], g[0]) for g in generics if g[0] not in ("Tmr_g", "RamTmr_g")]
    if any(g[0] == "RamTmr_g" for g in generics):
        genmap.append(("RamTmr_g", "false" if mode == "SINGLE_RAM" else "true"))
    body = [f"    i_dtmr : entity work.{name}_dtmr"]
    if genmap:
        body += ["        generic map (", associate(genmap), "        )"]
    body += ["        port map (", associate(portmap), "        );", ""] + checks
    return "\n".join([declaration + f"architecture adapter of {name} is", *signals, "begin", "", *body, "",
                      "end architecture;", ""])

def tested_private_cores():
    """
    Private cores with a testbench of their own. They have no wrappers in the sources.
    """
    cores = sorted((ROOT / "src").rglob("osh_*_private_*_core.vhd"))
    return [core for core in cores if any((ROOT / "test").glob(f"*/{core.stem[:-len('_core')]}"))]

def replace_sources(files, mode, out_dir):
    """
    Generate the adapters and replace the plain wrappers
    :param files: Paths of all source files
    :param mode: One of MODES
    :param out_dir: Directory for the generated files
    :return: Paths of all source files, with the adapters instead of the plain wrappers and with wrappers of the private
             cores that have a testbench
    """
    out_dir = Path(out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    generated = {}
    private = tested_private_cores()
    for path in private + (find_cores([ROOT / "src"]) if mode != "NONE" else []):
        core = parse_core(path)
        name, text = wrapper(core, dtmr=False)
        if mode == "LOCAL":
            text = local_adapter(text)
        elif mode != "NONE":
            text = dtmr_adapter(text, name, core[1], core[2], mode)
            if path in private:
                generated[f"{name}_dtmr.vhd"] = wrapper(core, dtmr=True)[1]
        generated[f"{name}.vhd"] = text
    for name, text in generated.items():
        target = out_dir / name
        if not target.exists() or target.read_text(encoding="utf-8") != text:
            target.write_text(text, encoding="utf-8")
    return [f for f in files if Path(f).name not in generated] + [str(out_dir / name) for name in generated]
