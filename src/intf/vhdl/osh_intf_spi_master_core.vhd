---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler, Switzerland
-- Authors: Oliver Bruendler, Franz Herzog
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple SPI-master
--
-- Documentation: doc/intf/osh_intf_spi_master.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_intf_spi_master of Open Logic.
-- Wrappers:
--   osh_intf_spi_master              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_intf_spi_master_dtmr         ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_intf_spi_master_core is
    generic (
        ClkFreq_g       : real;
        SclkFreq_g      : real                 := 1.0e6;
        MaxTransWidth_g : positive             := 32;
        CsHighTime_g    : real                 := 20.0e-9;
        SpiCpol_g       : natural range 0 to 1 := 1;
        SpiCpha_g       : natural range 0 to 1 := 1;
        SlaveCnt_g      : positive             := 1;
        LsbFirst_g      : boolean              := false;
        MosiIdleState_g : std_logic            := '0';
        Tmr_g           : tmr_mode_t           := TmrNone_c
    );
    port (
        -- Control Signals
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Command Interface
        Cmd_Valid      : in    tmr_sl_t(Tmr_g'range);
        Cmd_Ready      : out   tmr_sl_t(Tmr_g'range);
        Cmd_Slave      : in    tmr_slv_t(Tmr_g'range)(log2ceil(SlaveCnt_g) - 1 downto 0)      := (others => (others => '0'));
        Cmd_Data       : in    tmr_slv_t(Tmr_g'range)(MaxTransWidth_g - 1 downto 0)           := (others => (others => '0'));
        Cmd_TransWidth : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxTransWidth_g+1)-1 downto 0) := (others => toUslv(MaxTransWidth_g, log2(MaxTransWidth_g)+1));
        Cmd_CsHold     : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- Response Interface
        Resp_Valid     : out   tmr_sl_t(Tmr_g'range);
        Resp_Data      : out   tmr_slv_t(Tmr_g'range)(MaxTransWidth_g - 1 downto 0);
        -- SPI
        Spi_Sclk       : out   tmr_sl_t(Tmr_g'range);
        Spi_Mosi       : out   tmr_sl_t(Tmr_g'range);
        Spi_Miso       : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        Spi_Cs_n       : out   tmr_slv_t(Tmr_g'range)(SlaveCnt_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_intf_spi_master_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Types ***
    type State_t is (Idle_s, SftComp_s, ClkInact_s, ClkAct_s, CsHigh_s);

    -- *** Constants ***
    constant EntityName_c     : string  := "osh_intf_spi_master";
    constant ClkDiv_c         : natural := integer(round(ClkFreq_g/SclkFreq_g));
    constant ClkDivThres_c    : natural := ClkDiv_c / 2 - 1;
    constant CsHighCycles_c   : natural := integer(ceil(ClkFreq_g*CsHighTime_g));
    constant SclkFreqResult_c : real    := ClkFreq_g/(2.0*real(ClkDivThres_c+1));

    -- *** Two Process Method ***
    type TwoProcess_r is record
        State      : State_t;
        StateLast  : State_t;
        shiftReg   : std_logic_vector(MaxTransWidth_g - 1 downto 0);
        RdData     : std_logic_vector(MaxTransWidth_g - 1 downto 0);
        Spi_Cs_n   : std_logic_vector(SlaveCnt_g - 1 downto 0);
        Spi_Sclk   : std_logic;
        Spi_Mosi   : std_logic;
        ClkDivCnt  : integer range 0 to ClkDivThres_c;
        BitCnt     : integer range 0 to MaxTransWidth_g;
        CsHighCnt  : integer range 0 to CsHighCycles_c - 1;
        Busy       : std_logic;
        Done       : std_logic;
        MosiNext   : std_logic;
        TransWidth : integer range 0 to MaxTransWidth_g;
        CsHold     : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : State_t) return State_t is
    begin
        return State_t'val(tmrVote(State_t'pos(a), State_t'pos(b), State_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            State      => tmrVote(Regs(0).State, Regs(1).State, Regs(2).State),
            StateLast  => tmrVote(Regs(0).StateLast, Regs(1).StateLast, Regs(2).StateLast),
            shiftReg   => tmrVote(Regs(0).shiftReg, Regs(1).shiftReg, Regs(2).shiftReg),
            RdData     => tmrVote(Regs(0).RdData, Regs(1).RdData, Regs(2).RdData),
            Spi_Cs_n   => tmrVote(Regs(0).Spi_Cs_n, Regs(1).Spi_Cs_n, Regs(2).Spi_Cs_n),
            Spi_Sclk   => tmrVote(Regs(0).Spi_Sclk, Regs(1).Spi_Sclk, Regs(2).Spi_Sclk),
            Spi_Mosi   => tmrVote(Regs(0).Spi_Mosi, Regs(1).Spi_Mosi, Regs(2).Spi_Mosi),
            ClkDivCnt  => tmrVote(Regs(0).ClkDivCnt, Regs(1).ClkDivCnt, Regs(2).ClkDivCnt),
            BitCnt     => tmrVote(Regs(0).BitCnt, Regs(1).BitCnt, Regs(2).BitCnt),
            CsHighCnt  => tmrVote(Regs(0).CsHighCnt, Regs(1).CsHighCnt, Regs(2).CsHighCnt),
            Busy       => tmrVote(Regs(0).Busy, Regs(1).Busy, Regs(2).Busy),
            Done       => tmrVote(Regs(0).Done, Regs(1).Done, Regs(2).Done),
            MosiNext   => tmrVote(Regs(0).MosiNext, Regs(1).MosiNext, Regs(2).MosiNext),
            TransWidth => tmrVote(Regs(0).TransWidth, Regs(1).TransWidth, Regs(2).TransWidth),
            CsHold     => tmrVote(Regs(0).CsHold, Regs(1).CsHold, Regs(2).CsHold)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Signal required for automatic constraining
    signal SpiMiso_i : tmr_sl_t(Tmr_g'range);

    -- Synthesis attributes - preserve register
    attribute dont_merge of SpiMiso_i   : signal is DontMerge_SuppressChanges_c;
    attribute preserve of SpiMiso_i     : signal is Preserve_SuppressChanges_c;
    attribute keep of SpiMiso_i         : signal is Keep_SuppressChanges_c;
    attribute dont_touch of SpiMiso_i   : signal is DontTouch_SuppressChanges_c;
    attribute syn_keep of SpiMiso_i     : signal is SynKeep_SuppressChanges_c;
    attribute syn_preserve of SpiMiso_i : signal is SynPreserve_SuppressChanges_c;

    -- *** Functions and procedures ***
    function getClockLevel (ClkActive : boolean) return std_logic is
    begin
        if SpiCpol_g = 0 then
            if ClkActive then
                return '1';
            else
                return '0';
            end if;
        else
            if ClkActive then
                return '0';
            else
                return '1';
            end if;
        end if;
    end function;

    procedure shiftReg (
        BeforeShift         : in std_logic_vector(MaxTransWidth_g-1 downto 0);
        variable AfterShift : out std_logic_vector(MaxTransWidth_g-1 downto 0);
        InputBit            : in std_logic;
        variable OutputBit  : out std_logic;
        TransWidth          : in integer range 0 to MaxTransWidth_g) is
    begin
        if LsbFirst_g then
            OutputBit                := BeforeShift(0);
            AfterShift               := '0' & BeforeShift(BeforeShift'high downto 1);
            AfterShift(TransWidth-1) := InputBit;
        else
            OutputBit  := BeforeShift(TransWidth-1);
            AfterShift := BeforeShift(BeforeShift'high - 1 downto 0) & InputBit;
        end if;
    end procedure;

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
        report "osh_intf_spi_master_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
    assert abs(SclkFreqResult_c/SclkFreq_g - 1.0) < 0.1
        report errorMessage(EntityName_c, "SclkFreq_g is not within 10% of the actual Sclk frequency")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Proccess
        -------------------------------------------------------------------------------------------
        SpiMiso_i(copy) <= Spi_Miso(copy);

        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- *** hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Default Values ***
            v.Done := '0';

            -- *** State Machine ***
            case c.State is
                when Idle_s =>
                    -- Start of Transfer
                    if Cmd_Valid(copy) = '1' then
                        v.shiftReg   := Cmd_Data(copy);
                        v.State      := SftComp_s;
                        v.Busy       := '1';
                        v.TransWidth := fromUslv(Cmd_TransWidth(copy));
                        v.CsHold     := Cmd_CsHold(copy);
                        -- Assert only the selectec CS, put others to '1' for the case of CS hold in previous transfer
                        -- and now selecting a different slave
                        v.Spi_Cs_n                            := (others => '1');
                        v.Spi_Cs_n(fromUslv(Cmd_Slave(copy))) := '0';
                    end if;
                    v.CsHighCnt := 0;
                    v.ClkDivCnt := 0;
                    v.BitCnt    := 0;

                when SftComp_s =>
                    v.State := ClkInact_s;
                    -- Compensate shift for CPHA 0
                    if SpiCpha_g = 0 then
                        shiftReg(c.shiftReg, v.shiftReg, SpiMiso_i(copy), v.MosiNext, c.TransWidth);
                    end if;

                when ClkInact_s =>
                    v.Spi_Sclk := getClockLevel(false);
                    -- Apply/Latch data if required
                    if c.ClkDivCnt = 0 then
                        if SpiCpha_g = 0 then
                            v.Spi_Mosi := c.MosiNext;
                        else
                            shiftReg(c.shiftReg, v.shiftReg, SpiMiso_i(copy), v.MosiNext, c.TransWidth);
                        end if;
                    end if;
                    -- Clock period handling
                    if c.ClkDivCnt = ClkDivThres_c then
                        -- All bits done
                        if c.BitCnt = c.TransWidth then
                            v.Spi_Mosi := MosiIdleState_g;
                            v.State    := CsHigh_s;
                        -- Otherwise contintue
                        else
                            v.State := ClkAct_s;
                        end if;
                        v.ClkDivCnt := 0;
                    else
                        v.ClkDivCnt := c.ClkDivCnt + 1;
                    end if;

                when ClkAct_s =>
                    v.Spi_Sclk := getClockLevel(true);
                    -- Apply data if required
                    if c.ClkDivCnt = 0 then
                        if SpiCpha_g = 1 then
                            v.Spi_Mosi := c.MosiNext;
                        else
                            shiftReg(c.shiftReg, v.shiftReg, SpiMiso_i(copy), v.MosiNext, c.TransWidth);
                        end if;
                    end if;
                    -- Clock period handling
                    if c.ClkDivCnt = ClkDivThres_c then
                        v.State     := ClkInact_s;
                        v.ClkDivCnt := 0;
                        v.BitCnt    := c.BitCnt + 1;
                    else
                        v.ClkDivCnt := c.ClkDivCnt + 1;
                    end if;

                when CsHigh_s =>
                    -- Only de-assert CS if not Cmd_CsHold, otherwise keep CS asserted for next transfer
                    if c.CsHold = '0' then
                        v.Spi_Cs_n := (others => '1');
                    end if;
                    -- Return to idle handling
                    if c.CsHighCnt = CsHighCycles_c - 1 then
                        v.State  := Idle_s;
                        v.Busy   := '0';
                        v.Done   := '1';
                        v.RdData := c.shiftReg;
                    else
                        v.CsHighCnt := c.CsHighCnt + 1;
                    end if;

                -- coverage off
                when others => v.State := Idle_s; -- unreachable code, safe recovery
                -- coverage on
            end case;

            -- *** assign signal ***
            r_next(copy) <= v;
        end process;

        -------------------------------------------------------------------------------------------
        -- Outputs
        -------------------------------------------------------------------------------------------
        Cmd_Ready(copy)  <= not r_vote(copy).Busy;
        Resp_Valid(copy) <= r_vote(copy).Done;
        Resp_Data(copy)  <= r_vote(copy).RdData;
        Spi_Sclk(copy)   <= r_vote(copy).Spi_Sclk;
        Spi_Cs_n(copy)   <= r_vote(copy).Spi_Cs_n;
        Spi_Mosi(copy)   <= r_vote(copy).Spi_Mosi;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Proccess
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
                    r(i).State    <= Idle_s;
                    r(i).Spi_Cs_n <= (others => '1');
                    r(i).Spi_Sclk <= getClockLevel(false);
                    r(i).Busy     <= '0';
                    r(i).Done     <= '0';
                    r(i).Spi_Mosi <= MosiIdleState_g;
                end if;
            end if;
        end process;

    end generate;

end architecture;
