---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity splits every packet of a stream into chunks of ChunkBeats_g beats, each chunk
-- ending with Out_Last. The last chunk of a packet is shorter if the packet ends early (no
-- padding) and is marked by Out_InLast. Data passes through without added latency.
--
-- Documentation: doc/base/osh_base_chunker.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_chunker of Open Logic.
-- Wrappers:
--   osh_base_chunker                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_chunker_dtmr            ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_chunker_core is
    generic (
        Width_g      : positive;
        ChunkBeats_g : positive;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid   : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Be      : in    tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0) := (others => (others => '1'));
        In_Last    : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        -- Output
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Be     : out   tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0);
        Out_Last   : out   tmr_sl_t(Tmr_g'range);
        Out_InLast : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_chunker_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        BeatCnt : natural range 0 to ChunkBeats_g - 1;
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
            BeatCnt => tmrVote(Regs(0).BeatCnt, Regs(1).BeatCnt, Regs(2).BeatCnt)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_chunker_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v       : TwoProcess_r;
            variable ChunkEnd_v : std_logic;
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** End of the chunk: chunk full or end of the input packet ***
            if c.BeatCnt = ChunkBeats_g - 1 then
                ChunkEnd_v := '1';
            else
                ChunkEnd_v := In_Last(copy);
            end if;

            -- *** Count the beats of the current chunk ***
            if In_Valid(copy) = '1' and Out_Ready(copy) = '1' then
                if ChunkEnd_v = '1' then
                    v.BeatCnt := 0;
                else
                    v.BeatCnt := c.BeatCnt + 1;
                end if;
            end if;

            -- *** Outputs ***
            Out_Last(copy) <= ChunkEnd_v;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Pass-Through
        -------------------------------------------------------------------------------------------
        Out_Valid(copy)  <= In_Valid(copy);
        In_Ready(copy)   <= Out_Ready(copy);
        Out_Data(copy)   <= In_Data(copy);
        Out_Be(copy)     <= In_Be(copy);
        Out_InLast(copy) <= In_Last(copy);

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Process
    -----------------------------------------------------------------------------------------------
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).BeatCnt <= 0;
                end if;
            end if;
        end process;

    end generate;

end architecture;
