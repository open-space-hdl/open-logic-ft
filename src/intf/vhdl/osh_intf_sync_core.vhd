---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a simple double-stage synchronizer for synchronizing external
-- signals to the internal system clock.
--
-- Documentation: doc/intf/osh_intf_sync.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_sync of Open Logic.
-- Wrappers:
--   osh_intf_sync                    plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_sync_dtmr               ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_sync_core is
    generic (
        Width_g      : positive              := 1;
        RstLevel_g   : std_logic             := '0';
        SyncStages_g : positive range 2 to 4 := 2;
        AsyncReset_g : boolean               := false;
        ResetAll_g   : boolean               := false;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        -- control signals
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Input clock domain
        DataAsync : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        DataSync  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture struct of osh_intf_sync_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Types
    type SyncStages_t is array(0 to SyncStages_g - 2) of std_logic_vector(Width_g - 1 downto 0);

    -- Outputs of the synchronizer chains
    signal ChainOut : tmr_slv_t(0 to RegCopies_c - 1)(Width_g - 1 downto 0);

    -- Voted values, one element per copy of the logic
    signal DataSync_Vote : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of DataSync_Vote : signal is Keep_c;
    attribute syn_keep of DataSync_Vote   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_intf_sync_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Synchronizer chains ***
    -- There is one complete chain per copy of the registers. There is no logic between the registers of a
    -- chain, the chains are voted after the last stage. The copies can therefore arrive one cycle apart.
    -- Every register is reset, so ResetAll_g has no effect.
    g_chain : for i in 0 to RegCopies_c - 1 generate
        -- Copy of the logic that feeds this chain
        constant Src_c : natural := i mod Tmr_g'length;

        -- The name Reg0 is used in the constraints file
        signal Reg0 : std_logic_vector(Width_g - 1 downto 0) := (others => RstLevel_g);
        signal RegN : SyncStages_t                           := (others => (others => RstLevel_g));

        -- Synthesis attributes
        attribute shreg_extract of Reg0 : signal is ShregExtract_SuppressExtraction_c;
        attribute shreg_extract of RegN : signal is ShregExtract_SuppressExtraction_c;
        attribute syn_srlstyle of Reg0 : signal is SynSrlstyle_FlipFlops_c;
        attribute syn_srlstyle of RegN : signal is SynSrlstyle_FlipFlops_c;
        attribute dont_touch of Reg0 : signal is Keep_c;
        attribute dont_touch of RegN : signal is Keep_c;
        attribute dont_merge of Reg0 : signal is DontMerge_SuppressChanges_c;
        attribute dont_merge of RegN : signal is DontMerge_SuppressChanges_c;
        attribute preserve of Reg0 : signal is Preserve_SuppressChanges_c;
        attribute preserve of RegN : signal is Preserve_SuppressChanges_c;
        attribute syn_preserve of Reg0 : signal is SynPreserve_SuppressChanges_c;
        attribute syn_preserve of RegN : signal is SynPreserve_SuppressChanges_c;
        attribute syn_keep of Reg0 : signal is SynKeep_SuppressChanges_c;
        attribute syn_keep of RegN : signal is SynKeep_SuppressChanges_c;
        attribute async_reg of Reg0 : signal is AsyncReg_TreatAsync_c;
        attribute async_reg of RegN : signal is AsyncReg_TreatAsync_c;
        attribute syn_radhardlevel of Reg0 : signal is SynRadhardlevel_None_c;
        attribute syn_radhardlevel of RegN : signal is SynRadhardlevel_None_c;
    begin

        p_outff : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst(Src_c) = '1' then
                Reg0 <= (others => RstLevel_g);
                RegN <= (others => (others => RstLevel_g));
            elsif rising_edge(Clk) then
                Reg0    <= DataAsync(Src_c);
                RegN(0) <= Reg0;

                -- Synchronization
                for stg in 1 to RegN'high loop
                    RegN(stg) <= RegN(stg - 1);
                end loop;

                -- Reset
                if not AsyncReset_g and Rst(Src_c) = '1' then
                    Reg0 <= (others => RstLevel_g);
                    RegN <= (others => (others => RstLevel_g));
                end if;
            end if;
        end process;

        ChainOut(i) <= RegN(RegN'high);

    end generate;

    g_copy : for copy in Tmr_g'range generate

        DataSync_Vote(copy) <= tmrVote(ChainOut, Bypass(copy));
        DataSync(copy)      <= DataSync_Vote(copy);

    end generate;

end architecture;
