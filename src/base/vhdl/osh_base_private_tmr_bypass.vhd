---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- One signal per copy for the voters of a core. The signals are always '0', but the synthesis tool cannot know this: the
-- voters of the copies are different logic for the tool, so it does not merge them.
--
-- Documentation: doc/Tmr.md

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;

library work;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_private_tmr_bypass is
    generic (
        Tmr_g : tmr_mode_t
    );
    port (
        Bypass : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_private_tmr_bypass is

    -- Synthesis attributes - hide the constant
    attribute keep_hierarchy of rtl : architecture is KeepHierarchy_SuppressChanges_c;

begin

    Bypass <= (others => '0');

end architecture;
