---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements the memory (ROM or RAM) of osh_fix_coef_storage including the pipeline registers
-- of the read data. It is derived from olo_fix_coef_storage of Open Logic and does not contain any TMR.
--
-- This entity is private to osh_fix_coef_storage_core and not meant to be instantiated by users.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_attribute.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_string.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_coef_mem is
    generic (
        Depth_g       : positive;
        Fmt_g         : string;
        Init_g        : string;
        StorageType_g : string;
        RamBehavior_g : string;
        RdLatency_g   : positive;
        MemStyle_g    : string
    );
    port (
        Clk         : in    std_logic;
        -- Config Port (RAM only)
        Cfg_Addr    : in    std_logic_vector(log2Ceil(Depth_g) - 1 downto 0);
        Cfg_WrEna   : in    std_logic;
        Cfg_WrData  : in    std_logic_vector(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
        Cfg_RdData  : out   std_logic_vector(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
        -- Coefficient Port
        Coef_Addr   : in    std_logic_vector(log2Ceil(Depth_g) - 1 downto 0);
        Coef_RdEna  : in    std_logic;
        Coef_RdData : out   std_logic_vector(fixFmtWidthFromString(Fmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_coef_mem is

    -- *** Formats ***
    constant Fmt_c : FixFormat_t := cl_fix_format_from_string(Fmt_g);

    -- *** Types ***
    subtype Data_t is std_logic_vector(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
    type DataArray_t is array (natural range <>) of Data_t;

    -- *** Functions ***
    function initData return DataArray_t is
        constant InitReal_c : RealArray_t                   := fromString(Init_g);
        variable Data_v     : DataArray_t(0 to Depth_g - 1) := (others => (others => '0'));
    begin

        -- Initialize elements that have an initializer
        for i in 0 to InitReal_c'high loop
            Data_v(i) := cl_fix_from_real(InitReal_c(i), Fmt_c);
        end loop;

        return Data_v;
    end function;

    -- *** Signals ***
    signal CoefPipe : DataArray_t(1 to RdLatency_g);
    attribute shreg_extract of CoefPipe : signal is ShregExtract_SuppressExtraction_c;

begin

    -- *** ROM Implementation ***
    g_rom : if compareNoCase(StorageType_g, "ROM") generate
        -- Implemented as shared variable becaus attributes do not apply properly to constants
        shared variable Rom_v : DataArray_t(0 to Depth_g - 1) := initData;

        -- Synthesis attributes - control ROM style
        attribute rom_style of Rom_v    : variable is MemStyle_g;
        attribute romstyle of Rom_v     : variable is MemStyle_g;
        attribute syn_romstyle of Rom_v : variable is MemStyle_g;

    begin

        p_rom : process (Clk) is
        begin
            if rising_edge(Clk) then
                -- Read ROM
                if Coef_RdEna = '1' then
                    CoefPipe(1) <= Rom_v(fromUslv(Coef_Addr));
                end if;

                -- Read-data pipeline registers
                CoefPipe(2 to RdLatency_g) <= CoefPipe(1 to RdLatency_g-1);
            end if;
        end process;

        -- Assign outputs
        Coef_RdData <= CoefPipe(RdLatency_g);
        Cfg_RdData  <= (others => '0');

    end generate;

    -- *** RAM Implementation ***
    g_ram : if compareNoCase(StorageType_g, "RAM") generate
        -- Memory Array
        shared variable Ram_v : DataArray_t(0 to Depth_g - 1) := initData;

        -- Synthesis attributes - control RAM style
        attribute ram_style of Ram_v    : variable is MemStyle_g;
        attribute ramstyle of Ram_v     : variable is MemStyle_g;
        attribute syn_ramstyle of Ram_v : variable is MemStyle_g;

        -- Signals
        signal RdPipe : DataArray_t(1 to RdLatency_g);
        attribute shreg_extract of RdPipe : signal is ShregExtract_SuppressExtraction_c;

    begin

        -- RAM implementation
        -- Code optimized to be mapped efficiently by all vendors
        g_wbr : if compareNoCase(RamBehavior_g, "WBR") generate

            p_ram : process (Clk) is
            begin
                if rising_edge(Clk) then
                    -- RAM
                    if Cfg_WrEna = '1' then
                        Ram_v(fromUslv(Cfg_Addr)) := Cfg_WrData;
                    end if;
                    RdPipe(1)   <= Ram_v(fromUslv(Cfg_Addr));
                    CoefPipe(1) <= Ram_v(fromUslv(Coef_Addr));

                    -- Read-data pipeline registers
                    RdPipe(2 to RdLatency_g)   <= RdPipe(1 to RdLatency_g-1);
                    CoefPipe(2 to RdLatency_g) <= CoefPipe(1 to RdLatency_g-1);
                end if;
            end process;

        end generate;

        g_rbw : if compareNoCase(RamBehavior_g, "RBW") generate

            p_ram : process (Clk) is
            begin
                if rising_edge(Clk) then
                    -- RAM
                    RdPipe(1)   <= Ram_v(fromUslv(Cfg_Addr));
                    CoefPipe(1) <= Ram_v(fromUslv(Coef_Addr));
                    if Cfg_WrEna = '1' then
                        Ram_v(fromUslv(Cfg_Addr)) := Cfg_WrData;
                    end if;

                    -- Read-data pipeline registers
                    RdPipe(2 to RdLatency_g)   <= RdPipe(1 to RdLatency_g-1);
                    CoefPipe(2 to RdLatency_g) <= CoefPipe(1 to RdLatency_g-1);
                end if;
            end process;

        end generate;

        -- Assign outputs
        Cfg_RdData  <= RdPipe(RdLatency_g);
        Coef_RdData <= CoefPipe(RdLatency_g);

    end generate;

end architecture;
