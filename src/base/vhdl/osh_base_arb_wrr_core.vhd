---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler, Rene Brglez
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements an efficient weighted round-robin arbiter.
--
-- Documentation: doc/base/osh_base_arb_wrr.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_arb_wrr of Open Logic.
-- Wrappers:
--   osh_base_arb_wrr                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_arb_wrr_dtmr            ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_arb_wrr_core is
    generic (
        GrantWidth_g  : positive;
        WeightWidth_g : positive;
        Latency_g     : natural range 0 to 1 := 0;
        Tmr_g         : tmr_mode_t           := TmrNone_c
    );
    port (
        -- Control
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);

        -- Request Interface
        In_Valid  : in    tmr_sl_t(Tmr_g'range);
        Weights   : in    tmr_slv_t(Tmr_g'range)(WeightWidth_g*GrantWidth_g-1 downto 0);
        In_Req    : in    tmr_slv_t(Tmr_g'range)(GrantWidth_g-1 downto 0);

        -- Grant Interface
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Grant : out   tmr_slv_t(Tmr_g'range)(GrantWidth_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_arb_wrr_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Functions
    -- Generates a mask for the input request vector.
    -- Each bit is set to '1' if the corresponding weight is not zero, otherwise it is '0'.
    -- Effectively masks out requests with zero weight.
    function generateRequestWeightsMask (
        WeightsParam     : std_logic_vector;
        WeightWidthParam : positive;
        GrantWidthParam  : positive) return std_logic_vector is
        -- Variables
        variable RequestWeightsMask_v : std_logic_vector(GrantWidthParam-1 downto 0);
    begin

        for i in (GrantWidthParam-1) downto 0 loop
            if (unsigned(WeightsParam((i+1)*WeightWidthParam-1 downto i*WeightWidthParam)) /= 0) then
                RequestWeightsMask_v(i) := '1';
            else
                RequestWeightsMask_v(i) := '0';
            end if;
        end loop;

        return RequestWeightsMask_v;
    end function;

    -- Two Process Method
    type TwoProcess_r is record
        Valid      : std_logic;
        WeightCnt  : unsigned(WeightWidth_g - 1 downto 0);
        Weights    : std_logic_vector(WeightWidth_g * GrantWidth_g - 1 downto 0);
        Grant      : std_logic_vector(GrantWidth_g-1 downto 0);
        GrantIdx   : natural range 0 to GrantWidth_g - 1;
        Switchover : std_logic;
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
            Valid      => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid),
            WeightCnt  => tmrVote(Regs(0).WeightCnt, Regs(1).WeightCnt, Regs(2).WeightCnt),
            Weights    => tmrVote(Regs(0).Weights, Regs(1).Weights, Regs(2).Weights),
            Grant      => tmrVote(Regs(0).Grant, Regs(1).Grant, Regs(2).Grant),
            GrantIdx   => tmrVote(Regs(0).GrantIdx, Regs(1).GrantIdx, Regs(2).GrantIdx),
            Switchover => tmrVote(Regs(0).Switchover, Regs(1).Switchover, Regs(2).Switchover)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Component connection signals
    signal RrReq        : tmr_slv_t(Tmr_g'range)(GrantWidth_g-1 downto 0);
    signal RrGrant      : tmr_slv_t(Tmr_g'range)(GrantWidth_g-1 downto 0);
    signal RrGrantReady : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_arb_wrr_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        RrReq(copy) <= In_Req(copy) and generateRequestWeightsMask(Weights(copy), WeightWidth_g, GrantWidth_g);

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v                : TwoProcess_r;
            variable WeightCurrent_v     : unsigned(WeightWidth_g - 1 downto 0);
            variable WeighsUnflattened_v : StlvArray_t(0 to GrantWidth_g - 1)(WeightWidth_g - 1 downto 0);
        begin
            -- Hold variables stable
            c := r_vote(copy);
            v := c;

            -- Valid pipeline
            v.Valid := In_Valid(copy);

            -- Detect switchover to new requester
            if In_Valid(copy) = '1' then
                v.Weights := Weights(copy);
            end if;

            -- Switchover detection
            WeighsUnflattened_v := unflattenStlvArray(c.Weights, WeightWidth_g);
            WeightCurrent_v     := unsigned(WeighsUnflattened_v(c.GrantIdx));
            if ((c.WeightCnt >= WeightCurrent_v) and c.Valid = '1') or unsigned(c.Grant and In_Req(copy)) = 0 then
                v.Switchover := '1';
            end if;

            -- Switchover Execution
            RrGrantReady(copy) <= '0';
            if (v.Switchover = '1') and (In_Valid(copy) = '1') then
                v.Switchover       := '0';
                RrGrantReady(copy) <= '1';
                if unsigned(RrGrant(copy)) = 0 then
                    v.GrantIdx := 0;
                else
                    v.GrantIdx := getLeadingSetBitIndex(RrGrant(copy));
                end if;
                v.Grant     := RrGrant(copy);
                v.WeightCnt := to_unsigned(1, WeightWidth_g);
            elsif c.Valid = '1' then
                v.WeightCnt := v.WeightCnt + 1;
            end if;

            -- Write to signal
            r_next(copy) <= v;
        end process;

        -- *** Output Assignment ***
        g_latency : if (Latency_g = 1) generate
            Out_Valid(copy) <= r_vote(copy).Valid;
            Out_Grant(copy) <= r_vote(copy).Grant;
        end generate;

        g_no_latency : if (Latency_g = 0) generate
            Out_Valid(copy) <= r_next(copy).Valid;
            Out_Grant(copy) <= r_next(copy).Grant;
        end generate;

    end generate;

    -- *** Component Instantiations ***
    i_arb_rr : entity work.osh_base_arb_rr_core
        generic map (
            Width_g => GrantWidth_g,
            Tmr_g   => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Req    => RrReq,
            Out_Ready => RrGrantReady,
            Out_Grant => RrGrant
        );

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).Valid      <= '0';
                    r(i).GrantIdx   <= 0;
                    r(i).WeightCnt  <= (others => '0');
                    r(i).Weights    <= (others => '0');
                    r(i).Switchover <= '1';
                end if;
            end if;
        end process;

    end generate;

end architecture;
