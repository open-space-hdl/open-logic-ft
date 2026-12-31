---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a debouncer for button and switch inputs. It contains a
-- double stage synchronizer to synchronize those inputs to the clock.
--
-- Documentation: doc/intf/osh_intf_debounce.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_debounce of Open Logic.
-- Wrappers:
--   osh_intf_debounce                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_debounce_dtmr           ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_debounce_core is
    generic (
        ClkFrequency_g : real;
        DebounceTime_g : real                  := 20.0e-3;
        Width_g        : positive              := 1;
        IdleLevel_g    : std_logic             := '0';
        Mode_g         : string                := "LOW_LATENCY";  -- LOW_LATENCY or GLITCH_FILTER
        SyncStages_g   : positive range 2 to 4 := 2;
        Tmr_g          : tmr_mode_t            := TmrNone_c
    );
    port (
        -- control signals
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input clock domain
        DataAsync : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        DataOut   : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture struct of osh_intf_debounce_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Time Constants
    -- Idea is to have a counter in the range 15-31 for each bit
    constant EntityName_c          : string  := "osh_intf_debounce";
    constant TargetTickFrequency_c : real    := 1.0/(DebounceTime_g/31.0);
    constant TickCycles_c          : real    := ceil(ClkFrequency_g/TargetTickFrequency_c);
    constant ActualTickFrequency_c : real    := ClkFrequency_g/TickCycles_c;
    constant DebounceTicks_c       : integer := integer(ceil(DebounceTime_g*ActualTickFrequency_c));
    constant UseStrobeDiv_c        : boolean := integer(TickCycles_c) >= 2;

    -- Other Constants
    constant Bits_c : integer := DataAsync(0)'length;

    -- Instantiation Signals
    signal DataSync : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal Tick     : tmr_sl_t(Tmr_g'range);

    -- Types
    subtype Cnt_t is integer range 0 to DebounceTicks_c;
    type Cnt_a is array (0 to Bits_c-1) of Cnt_t;

    -- Two process record
    type TwoProcess_r is record
        StableCnt : Cnt_a;
        LastState : std_logic_vector(Bits_c-1 downto 0);
        IsStable  : std_logic_vector(Bits_c-1 downto 0);
        DataOut   : std_logic_vector(Bits_c-1 downto 0);
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Cnt_a) return Cnt_a is
        variable Result_v : Cnt_a;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            StableCnt => tmrVote(Regs(0).StableCnt, Regs(1).StableCnt, Regs(2).StableCnt),
            LastState => tmrVote(Regs(0).LastState, Regs(1).LastState, Regs(2).LastState),
            IsStable  => tmrVote(Regs(0).IsStable, Regs(1).IsStable, Regs(2).IsStable),
            DataOut   => tmrVote(Regs(0).DataOut, Regs(1).DataOut, Regs(2).DataOut)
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
        report "osh_intf_debounce_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert compareNoCase(Mode_g, "GLITCH_FILTER") or compareNoCase(Mode_g, "LOW_LATENCY")
        report errorMessage(EntityName_c, "Illegal Mode_g - " & Mode_g)
        severity failure;

    assert DebounceTicks_c >= 10
        report errorMessage(EntityName_c, "DebounceTime too short (must be >= 10 clock cycles) - " &
               "DebounceTime_g=" & real'image(DebounceTime_g) & " ClkFrequency_g=" & real'image(ClkFrequency_g))
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- Hold variables stable
            c := r_vote(copy);
            v := c;

            for i in 0 to DataAsync(copy)'length-1 loop

                -- Counter Update & Stablity Detection
                if Tick(copy) = '1' then
                    if c.StableCnt(i) = DebounceTicks_c then
                        v.IsStable(i) := '1';
                    else
                        v.StableCnt(i) := c.Stablecnt(i) + 1;
                    end if;
                end if;

                -- Reset counters on state change
                if DataSync(copy)(i) /= c.LastState(i) then
                    v.StableCnt(i) := 0;
                    v.IsStable(i)  := '0';
                end if;

                -- GLITCH_FILTER mode
                if compareNoCase(Mode_g, "GLITCH_FILTER") then
                    -- Only forward signal once stable
                    if c.IsStable(i) = '1' then
                        v.DataOut(i) := c.LastState(i);
                    end if;
                end if;

                -- LOW_LATENCY mode
                if compareNoCase(Mode_g, "LOW_LATENCY") then
                    -- Forward new state whenever signal is stable (including first edge)
                    if c.IsStable(i) = '1' then
                        v.DataOut(i) := DataSync(copy)(i);
                    end if;
                end if;
            end loop;

            -- Update last state
            v.LastState := DataSync(copy);

            -- Outputs
            DataOut(copy) <= c.DataOut;

            -- Assign to signal
            r_next(copy) <= v;
        end process;

        g_no_strobe : if not UseStrobeDiv_c generate
            Tick(copy) <= '1';
        end generate;

    end generate;

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                -- normal operation
                r(i) <= r_next(Src_c);
                -- reset
                if Rst(Src_c) = '1' then
                    r(i).StableCnt <= (others => DebounceTicks_c);
                    r(i).LastState <= (others => IdleLevel_g);
                    r(i).IsStable  <= (others => '1');
                    r(i).DataOut   <= (others => IdleLevel_g);
                end if;
            end if;
        end process;

    end generate;

    -- *** Component Instantiations ***
    -- Synchronizer
    i_sync : entity work.osh_intf_sync_core
        generic map (
            Width_g      => Width_g,
            RstLevel_g   => IdleLevel_g,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            DataAsync => DataAsync,
            DataSync  => DataSync
        );

    -- Tick Generator
    g_use_strobe : if UseStrobeDiv_c generate

        i_tickgen : entity work.osh_base_strobe_gen_core
            generic map (
                FreqClkHz_g    => ClkFrequency_g,
                FreqStrobeHz_g => ActualTickFrequency_c,
                Tmr_g          => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                Out_Valid => Tick
            );

    end generate;

end architecture;
