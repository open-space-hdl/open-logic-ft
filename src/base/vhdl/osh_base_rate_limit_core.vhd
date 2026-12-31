---------------------------------------------------------------------------------------------------
-- Copyright (c) 2025 by Oliver Bruendler
-- Author: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This component limits the rate of AXI4-Stream style handshaked interfaces to a specified
-- maximum data rate. It can be used to avoid overloading downstream components. This is especially
-- useful when interfacing to components that have limited processing capabilities and do not
-- support back-pressure (i.e. do not de-assert Ready signals).
--
-- The component has two modes of operation:
-- - BLOCK: Forward short bursts at full speed but limit average rate over fixed periods
-- - SMOOTH: Space samples evenly over time to achieve constant output data rate
--
-- Documentation: doc/base/osh_base_rate_limit.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_rate_limit of Open Logic.
-- Wrappers:
--   osh_base_rate_limit              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_rate_limit_dtmr         ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_rate_limit_core is
    generic (
        Width_g         : positive;
        RegisterReady_g : boolean    := true;
        Mode_g          : string     := "SMOOTH";
        Period_g        : positive;
        MaxSamples_g    : positive   := 1;
        RuntimeCfg_g    : boolean    := false;
        Tmr_g           : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Data        : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        In_Valid       : in    tmr_sl_t(Tmr_g'range)                                     := (others => '1');
        In_Ready       : out   tmr_sl_t(Tmr_g'range);
        -- Output Data
        Out_Data       : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Valid      : out   tmr_sl_t(Tmr_g'range);
        Out_Ready      : in    tmr_sl_t(Tmr_g'range)                                     := (others => '1');
        -- Configuration Ports (for RuntimeCfg_g = true)
        Cfg_Period     : in    tmr_slv_t(Tmr_g'range)(log2ceil(Period_g)-1 downto 0)     := (others => toUslv(Period_g-1, log2ceil(Period_g)));
        Cfg_MaxSamples : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxSamples_g)-1 downto 0) := (others => toUslv(MaxSamples_g-1, log2ceil(MaxSamples_g)))
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_rate_limit_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c : string := "osh_base_rate_limit";

    -- Signals
    signal Input_Ready : tmr_sl_t(Tmr_g'range);
    signal Input_Valid : tmr_sl_t(Tmr_g'range);
    signal Input_Data  : tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_rate_limit_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert MaxSamples_g <= Period_g
        report errorMessage(EntityName_c, "MaxSamples_g (" & integer'image(MaxSamples_g) &
               ") must be <= Period_g (" & integer'image(Period_g) & ")")
        severity failure;

    assert compareNoCase(Mode_g, "SMOOTH") or compareNoCase(Mode_g, "BLOCK")
        report errorMessage(EntityName_c, "Mode_g must be either ""SMOOTH"" or ""BLOCK"", got """ & Mode_g & """")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        -- Ready unregistered
        g_ready_unregistered : if not RegisterReady_g generate
            Input_Valid(copy) <= In_Valid(copy);
            In_Ready(copy)    <= Input_Ready(copy);
            Input_Data(copy)  <= In_Data(copy);
        end generate;

        -- *** Generate statement for NO RATE LIMIT ***
        -- Period_g = 1 means that there is no rate limit because every clock cycle a
        -- sample can be transferred.
        g_no_rate_limit : if Period_g = 1 generate
            -- Direct wire-through without any rate limiting
            Out_Valid(copy)   <= Input_Valid(copy);
            Input_Ready(copy) <= Out_Ready(copy);
            Out_Data(copy)    <= Input_Data(copy);
        end generate;

    end generate;

    -- *** Add Input Register if Required ***
    -- Ready registered
    g_ready_registered : if RegisterReady_g generate

        i_pl_stage : entity work.osh_base_pl_stage_core
            generic map (
                Width_g => Width_g,
                Tmr_g   => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => In_Data,
                In_Valid  => In_Valid,
                In_Ready  => In_Ready,
                Out_Data  => Input_Data,
                Out_Valid => Input_Valid,
                Out_Ready => Input_Ready
            );

    end generate;

    -- *** Generate statement for ACTIVE RATE LIMIT when Period_g > 1 ***
    g_rate_limit : if Period_g > 1 generate
        -- Two process method signals
        type TwoProcess_r is record
            -- SMOOTH mode signals
            SmoothCounter  : unsigned(log2ceil(Period_g+MaxSamples_g)-1 downto 0);
            -- BLOCK mode signals
            PeriodCounter  : integer range 0 to Period_g-1;
            SamplesCounter : integer range 0 to MaxSamples_g+1;
            -- Runtime configuration signals
            CfgPeriod      : std_logic_vector(log2ceil(Period_g)-1 downto 0);
            CfgMaxSamples  : std_logic_vector(log2ceil(MaxSamples_g)-1 downto 0);
            CfgSmoothLimit : unsigned(log2ceil(Period_g)-1 downto 0);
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
                SmoothCounter  => tmrVote(Regs(0).SmoothCounter, Regs(1).SmoothCounter, Regs(2).SmoothCounter),
                PeriodCounter  => tmrVote(Regs(0).PeriodCounter, Regs(1).PeriodCounter, Regs(2).PeriodCounter),
                SamplesCounter => tmrVote(Regs(0).SamplesCounter, Regs(1).SamplesCounter, Regs(2).SamplesCounter),
                CfgPeriod      => tmrVote(Regs(0).CfgPeriod, Regs(1).CfgPeriod, Regs(2).CfgPeriod),
                CfgMaxSamples  => tmrVote(Regs(0).CfgMaxSamples, Regs(1).CfgMaxSamples, Regs(2).CfgMaxSamples),
                CfgSmoothLimit => tmrVote(Regs(0).CfgSmoothLimit, Regs(1).CfgSmoothLimit, Regs(2).CfgSmoothLimit)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        -- Internal signals to avoid reading back output ports
        signal Out_Valid_i : tmr_sl_t(Tmr_g'range);
        signal In_Ready_i  : tmr_sl_t(Tmr_g'range);
        signal AllowSample : tmr_sl_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            -- Combinatorial process
            p_comb : process (all) is
                variable c, v             : TwoProcess_r;
                variable OutputTransfer_v : boolean;
                variable PeriodMin1_v     : natural; -- Period minus 1
                variable MaxSamples_v     : natural;
                variable SmoothLimit_v    : natural;
            begin
                -- Hold variables stable
                c := r_vote(copy);
                v := c;

                -- Register Runtime Configuration signals
                if RuntimeCfg_g then
                    v.CfgPeriod     := to01(Cfg_Period(copy));
                    v.CfgMaxSamples := to01(Cfg_MaxSamples(copy));
                    -- to01 and resize required to workaround simulation issues. Functionally they do not
                    -- have impact so this is tolerable.
                    v.CfgSmoothLimit := unsigned(to01(Cfg_Period(copy))) - resize(unsigned(to01(Cfg_MaxSamples(copy))), Cfg_Period(copy)'length);
                    PeriodMin1_v     := fromUslv(to01(c.CfgPeriod)); -- This is period minus 1 because the definition of the port is like that
                    MaxSamples_v     := fromUslv(to01(c.CfgMaxSamples))+1;
                    SmoothLimit_v    := to_integer(c.CfgSmoothLimit);
                    -- synthesis translate_off
                    assert MaxSamples_v <= PeriodMin1_v+1
                        report errorMessage(EntityName_c, "Runtime configured requires Cfg_MaxSamples <= Cfg_Period")
                        severity failure;
                    -- synthesis translate_on
                else
                    PeriodMin1_v  := Period_g - 1;
                    MaxSamples_v  := MaxSamples_g;
                    SmoothLimit_v := Period_g - MaxSamples_g; -- off by one correction
                end if;

                -- Detect successful output transfer (rate limiter output to downstream)
                OutputTransfer_v := (Out_Valid_i(copy) = '1' and Out_Ready(copy) = '1');

                -- SMOOTH Mode Logic
                if compareNoCase(Mode_g, "SMOOTH") then

                    -- Update counter: either decrement (on transfer) OR increment (building credit)
                    if OutputTransfer_v then
                        v.SmoothCounter := c.SmoothCounter - SmoothLimit_v;
                    elsif c.SmoothCounter < SmoothLimit_v then
                        v.SmoothCounter := c.SmoothCounter + MaxSamples_v;
                    end if;

                    -- Allow sample logic
                    if c.SmoothCounter >= SmoothLimit_v then
                        AllowSample(copy) <= '1';
                    else
                        AllowSample(copy) <= '0';
                    end if;

                -- BLOCK Mode Logic
                else -- Mode_g = "BLOCK"

                    -- Samples counting (increment only when actually outputting)
                    if OutputTransfer_v then
                        v.SamplesCounter := c.SamplesCounter + 1;
                    end if;

                    -- Period Handling
                    if c.PeriodCounter >= PeriodMin1_v then
                        v.PeriodCounter  := 0;
                        v.SamplesCounter := 0;
                    else
                        v.PeriodCounter := c.PeriodCounter + 1;
                    end if;

                    -- Allow sample logic
                    if c.SamplesCounter < MaxSamples_v then
                        AllowSample(copy) <= '1';
                    else
                        AllowSample(copy) <= '0';
                    end if;
                end if;

                -- Assign to next state
                r_next(copy) <= v;
            end process;

            -- Gated handshaking signals
            Out_Valid_i(copy) <= Input_Valid(copy) and AllowSample(copy);
            In_Ready_i(copy)  <= Out_Ready(copy) and AllowSample(copy);

            -- Output Port Assignment
            Out_Valid(copy)   <= Out_Valid_i(copy);
            Input_Ready(copy) <= In_Ready_i(copy);
            Out_Data(copy)    <= Input_Data(copy);

        end generate;

        -- Sequential process
        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i).SmoothCounter  <= (others => '0');
                        r(i).PeriodCounter  <= 0;
                        r(i).SamplesCounter <= 0;
                        r(i).CfgPeriod      <= toUslv(Period_g-1, Cfg_Period(Src_c)'length);
                        r(i).CfgMaxSamples  <= toUslv(MaxSamples_g-1, Cfg_MaxSamples(Src_c)'length);
                        r(i).CfgSmoothLimit <= to_unsigned(Period_g - MaxSamples_g + 1, Cfg_Period(Src_c)'length);
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;
