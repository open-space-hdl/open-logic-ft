---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a fixed-point coefficient storage. The storage can be ROM or RAM and if
-- it is a RAM, it can be written and read from outside (to update coefficients at runtime).
--
-- Documentation: doc/fix/osh_fix_coef_storage.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_coef_storage of Open Logic.
-- Wrappers:
--   osh_fix_coef_storage         plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_coef_storage_dtmr    ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one memory per copy of the logic, or a single memory with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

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
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_coef_storage_core is
    generic (
        -- Functionality
        Depth_g       : positive;
        Fmt_g         : string;
        Init_g        : string     := "0.0";
        StorageType_g : string     := "ROM";
        RamReadback_g : boolean    := false;
        RamBehavior_g : string     := "RBW";
        RdLatency_g   : positive   := 1;
        MemStyle_g    : string     := "auto";
        Tmr_g         : tmr_mode_t := TmrNone_c;
        RamTmr_g      : boolean    := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);
        -- Config Port
        Cfg_Addr     : in    tmr_slv_t(Tmr_g'range)(log2Ceil(Depth_g) - 1 downto 0)            := (others => (others => '0'));
        Cfg_WrEna    : in    tmr_sl_t(Tmr_g'range)                                             := (others => '0');
        Cfg_WrData   : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(Fmt_g) - 1 downto 0) := (others => (others => '0'));
        Cfg_RdEna    : in    tmr_sl_t(Tmr_g'range)                                             := (others => '0');
        Cfg_RdData   : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
        Cfg_RdValid  : out   tmr_sl_t(Tmr_g'range);
        -- Coefficient Port
        Coef_Addr    : in    tmr_slv_t(Tmr_g'range)(log2Ceil(Depth_g) - 1 downto 0)            := (others => (others => '0'));
        Coef_RdEna   : in    tmr_sl_t(Tmr_g'range)                                             := (others => '0');
        Coef_RdData  : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(Fmt_g) - 1 downto 0);
        Coef_RdValid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_coef_storage_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);
    constant RamCopies_c : positive := tmrRamCopies(Tmr_g, RamTmr_g);

    -- *** Constants ***
    constant EntityName_c : string   := "osh_fix_coef_storage";
    constant Width_c      : positive := fixFmtWidthFromString(Fmt_g);

    -- *** Signals ***
    -- One element per copy of the memory
    signal MemCfg_Addr    : tmr_slv_t(0 to RamCopies_c - 1)(log2Ceil(Depth_g) - 1 downto 0);
    signal MemCfg_WrEna   : tmr_sl_t(0 to RamCopies_c - 1);
    signal MemCfg_WrData  : tmr_slv_t(0 to RamCopies_c - 1)(Width_c - 1 downto 0);
    signal MemCfg_RdData  : tmr_slv_t(0 to RamCopies_c - 1)(Width_c - 1 downto 0);
    signal MemCoef_Addr   : tmr_slv_t(0 to RamCopies_c - 1)(log2Ceil(Depth_g) - 1 downto 0);
    signal MemCoef_RdEna  : tmr_sl_t(0 to RamCopies_c - 1);
    signal MemCoef_RdData : tmr_slv_t(0 to RamCopies_c - 1)(Width_c - 1 downto 0);

    -- Two Process Method
    type TwoProcess_r is record
        CoefValid : std_logic_vector(1 to RdLatency_g);
        CfgValid  : std_logic_vector(1 to RdLatency_g);
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            CoefValid => tmrVote(Regs(0).CoefValid, Regs(1).CoefValid, Regs(2).CoefValid),
            CfgValid  => tmrVote(Regs(0).CfgValid, Regs(1).CfgValid, Regs(2).CfgValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Synthesis attributes - Suppress shift register extraction
    attribute shreg_extract of r : signal is ShregExtract_SuppressExtraction_c;

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Voted values, one element per copy of the logic
    signal Coef_RdData_Vote : tmr_slv_t(Tmr_g'range)(Width_c - 1 downto 0);
    signal Cfg_RdData_Vote  : tmr_slv_t(Tmr_g'range)(Width_c - 1 downto 0);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of Coef_RdData_Vote, Cfg_RdData_Vote : signal is Keep_c;
    attribute syn_keep of Coef_RdData_Vote, Cfg_RdData_Vote   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_fix_coef_storage_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    -- synthesis translate_off
    assert compareNoCase(StorageType_g, "RAM") or compareNoCase(StorageType_g, "ROM")
        report errorMessage(EntityName_c, "Invalid StorageType_g. Allowed values are 'RAM' and 'ROM'.")
        severity error;
    assert compareNoCase(RamBehavior_g, "RBW") or compareNoCase(RamBehavior_g, "WBR")
        report errorMessage(EntityName_c, "Invalid RamBehavior_g. Allowed values are 'RBW' and 'WBR'.")
        severity error;
    -- synthesis translate_on

    -- *** Memories ***
    g_mem : for i in 0 to RamCopies_c - 1 generate

        -- One memory per copy of the logic
        g_direct : if RamCopies_c = Tmr_g'length generate
            MemCfg_Addr(i)   <= Cfg_Addr(i);
            MemCfg_WrEna(i)  <= Cfg_WrEna(i);
            MemCfg_WrData(i) <= Cfg_WrData(i);
            MemCoef_Addr(i)  <= Coef_Addr(i);
            MemCoef_RdEna(i) <= Coef_RdEna(i);
        end generate;

        -- One memory for three copies of the logic: the memory and the voters are single points of failure
        g_vote : if RamCopies_c /= Tmr_g'length generate
            MemCfg_Addr(i)   <= tmrVote(Cfg_Addr);
            MemCfg_WrEna(i)  <= tmrVote(Cfg_WrEna);
            MemCfg_WrData(i) <= tmrVote(Cfg_WrData);
            MemCoef_Addr(i)  <= tmrVote(Coef_Addr);
            MemCoef_RdEna(i) <= tmrVote(Coef_RdEna);
        end generate;

        i_mem : entity work.osh_fix_private_coef_mem
            generic map (
                Depth_g       => Depth_g,
                Fmt_g         => Fmt_g,
                Init_g        => Init_g,
                StorageType_g => StorageType_g,
                RamBehavior_g => RamBehavior_g,
                RdLatency_g   => RdLatency_g,
                MemStyle_g    => MemStyle_g
            )
            port map (
                Clk         => Clk,
                Cfg_Addr    => MemCfg_Addr(i),
                Cfg_WrEna   => MemCfg_WrEna(i),
                Cfg_WrData  => MemCfg_WrData(i),
                Cfg_RdData  => MemCfg_RdData(i),
                Coef_Addr   => MemCoef_Addr(i),
                Coef_RdEna  => MemCoef_RdEna(i),
                Coef_RdData => MemCoef_RdData(i)
            );

    end generate;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Read Data ***
        -- The content of the memories is not corrected. It is voted once per copy of the logic after the read.
        Coef_RdData_Vote(copy) <= tmrVote(MemCoef_RdData, Bypass(copy));
        Cfg_RdData_Vote(copy)  <= tmrVote(MemCfg_RdData, Bypass(copy));

        Coef_RdData(copy) <= Coef_RdData_Vote(copy);
        Cfg_RdData(copy)  <= Cfg_RdData_Vote(copy) when RamReadback_g else (others => '0');

        -- *** Read Valid ***
        -- The read data registers are memory: they are neither reset nor triplicated for local TMR.
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            v.CoefValid(1)                := Coef_RdEna(copy);
            v.CoefValid(2 to RdLatency_g) := c.CoefValid(1 to RdLatency_g-1);

            -- The coefficients can only be read back from a RAM
            if RamReadback_g and compareNoCase(StorageType_g, "RAM") then
                v.CfgValid(1) := Cfg_RdEna(copy);
            else
                v.CfgValid(1) := '0';
            end if;
            v.CfgValid(2 to RdLatency_g) := c.CfgValid(1 to RdLatency_g-1);

            r_next(copy) <= v;
        end process;

        Coef_RdValid(copy) <= r_vote(copy).CoefValid(RdLatency_g);
        Cfg_RdValid(copy)  <= r_vote(copy).CfgValid(RdLatency_g);

    end generate;

    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).CoefValid <= (others => '0');
                    r(i).CfgValid  <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

end architecture;
