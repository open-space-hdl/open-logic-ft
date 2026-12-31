---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a reset generator. It generates a pulse of the specified duration
-- after FPGA configuration. The reset output is High-Active according to the
-- Open-Logic definitions. The reset generator also allows synchronizing
-- asynchronous resets to the output clock domain.
--
-- Documentation: doc/base/osh_base_reset_gen.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_reset_gen of Open Logic.
-- Wrappers:
--   osh_base_reset_gen               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_reset_gen_dtmr          ports with suffix _0/_1/_2, distributed TMR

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
entity osh_base_reset_gen_core is
    generic (
        RstPulseCycles_g   : positive range 3 to positive'high := 3;
        RstInPolarity_g    : std_logic                         := '1';
        AsyncResetOutput_g : boolean                           := false;
        SyncStages_g       : positive range 2 to 4             := 2;
        Tmr_g              : tmr_mode_t                        := TmrNone_c
    );
    port (
        Clk    : in    std_logic;
        RstOut : out   tmr_sl_t(Tmr_g'range);
        RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => not RstInPolarity_g)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture struct of osh_base_reset_gen_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Pulse prolongation
    constant PulseCntMax_c : natural := max(RstPulseCycles_g-4, 0);

    -- Outputs of the synchronizer chains, one element per copy of the registers
    signal ChainOut : tmr_sl_t(0 to RegCopies_c - 1);

    -- Synchronized reset
    signal RstSync : tmr_sl_t(Tmr_g'range);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of RstSync : signal is Keep_c;
    attribute syn_keep of RstSync   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_reset_gen_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Synchronizer chains ***
    -- There is one complete chain per copy of the registers, voted after the last stage.
    g_chain : for i in 0 to RegCopies_c - 1 generate
        -- Copy of the logic that feeds this chain
        constant Src_c : natural := i mod Tmr_g'length;

        -- The names RstSyncChain and DsSync are used in the constraints file
        signal RstSyncChain : std_logic_vector(2 downto 0)              := "111";
        signal DsSync       : std_logic_vector(SyncStages_g-1 downto 0) := (others => '1');

        -- Synthesis attributes
        attribute shreg_extract of RstSyncChain : signal is ShregExtract_SuppressExtraction_c;
        attribute shreg_extract of DsSync       : signal is ShregExtract_SuppressExtraction_c;
        attribute syn_srlstyle of RstSyncChain : signal is SynSrlstyle_FlipFlops_c;
        attribute syn_srlstyle of DsSync       : signal is SynSrlstyle_FlipFlops_c;
        attribute dont_touch of RstSyncChain : signal is Keep_c;
        attribute dont_touch of DsSync       : signal is Keep_c;
        attribute dont_merge of RstSyncChain : signal is DontMerge_SuppressChanges_c;
        attribute dont_merge of DsSync       : signal is DontMerge_SuppressChanges_c;
        attribute preserve of RstSyncChain : signal is Preserve_SuppressChanges_c;
        attribute preserve of DsSync       : signal is Preserve_SuppressChanges_c;
        attribute syn_preserve of RstSyncChain : signal is SynPreserve_SuppressChanges_c;
        attribute syn_preserve of DsSync       : signal is SynPreserve_SuppressChanges_c;
        attribute syn_keep of RstSyncChain : signal is SynKeep_SuppressChanges_c;
        attribute syn_keep of DsSync       : signal is SynKeep_SuppressChanges_c;
        attribute async_reg of RstSyncChain : signal is AsyncReg_TreatAsync_c;
        attribute async_reg of DsSync       : signal is AsyncReg_TreatAsync_c;
        attribute syn_radhardlevel of RstSyncChain : signal is SynRadhardlevel_None_c;
        attribute syn_radhardlevel of DsSync       : signal is SynRadhardlevel_None_c;
    begin

        -- Reset input synchronization
        p_rstsync : process (RstIn, Clk) is
        begin
            if RstIn(Src_c) = RstInPolarity_g then
                RstSyncChain <= (others => '1');
            elsif rising_edge(Clk) then
                RstSyncChain <= RstSyncChain(RstSyncChain'left - 1 downto 0) & '0';
            end if;
        end process;

        -- For async reset output, the output of the first synchronizer is used directly
        g_async : if AsyncResetOutput_g generate
            ChainOut(i) <= RstSyncChain(RstSyncChain'left);
        end generate;

        -- For sync reset output, synchronize the assertion of the reset as well
        g_sync : if not AsyncResetOutput_g generate

            p_sync : process (Clk) is
            begin
                if rising_edge(Clk) then
                    DsSync <= DsSync(DsSync'left - 1 downto 0) & RstSyncChain(RstSyncChain'left);
                end if;
            end process;

            ChainOut(i) <= DsSync(DsSync'left);
        end generate;

    end generate;

    g_copy : for copy in Tmr_g'range generate

        RstSync(copy) <= tmrVote(ChainOut, Bypass(copy));

        -- *** No prolongation required ***
        g_direct : if RstPulseCycles_g <= 3 generate
            RstOut(copy) <= RstSync(copy);
        end generate;

    end generate;

    -- *** Prolong reset pulse ***
    g_prolong : if RstPulseCycles_g > 3 generate
        type TwoProcess_r is record
            PulseCnt : integer range 0 to PulseCntMax_c;
            RstPulse : std_logic;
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
                PulseCnt => tmrVote(Regs(0).PulseCnt, Regs(1).PulseCnt, Regs(2).PulseCnt),
                RstPulse => tmrVote(Regs(0).RstPulse, Regs(1).RstPulse, Regs(2).RstPulse)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1) := (others => (PulseCnt => 0, RstPulse => '1'));
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                if RstSync(copy) = '1' then
                    v.PulseCnt := 0;
                    v.RstPulse := '1';
                elsif c.PulseCnt = PulseCntMax_c then
                    v.RstPulse := '0';
                else
                    v.PulseCnt := c.PulseCnt + 1;
                end if;

                r_next(copy) <= v;
            end process;

            -- For async output, the asynchronous assertion must be forwarded
            RstOut(copy) <= r_vote(copy).RstPulse or RstSync(copy) when AsyncResetOutput_g else r_vote(copy).RstPulse;

        end generate;

        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                end if;
            end process;

        end generate;

    end generate;

end architecture;
