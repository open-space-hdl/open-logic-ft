---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Benoit Stef & Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a delay element. It is either implemented in BRAM & SRL. The output
-- is always a fabric register for improved timing.
-- The delay is settable by a input and not fixed as the osh_base_delay.
-- Changes in delay value are present at the output within less than 5 samlpes.
--
-- Documentation: doc/base/osh_base_delay_cfg.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_delay_cfg of Open Logic.
-- Wrappers:
--   osh_base_delay_cfg               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_delay_cfg_dtmr          ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_delay_cfg_core is
    generic (
        Width_g       : positive;
        MaxDelay_g    : positive   := 256;
        SupportZero_g : boolean    := false;
        RamBehavior_g : string     := "RBW";
        RamStyle_g    : string     := "auto";
        Tmr_g         : tmr_mode_t := TmrNone_c;
        RamTmr_g      : boolean    := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk      : in    std_logic;
        Rst      : in    tmr_sl_t(Tmr_g'range);
        Delay    : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxDelay_g+1)-1 downto 0);
        -- Data
        In_Data  : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data : out   tmr_slv_t(Tmr_g'range)((Width_g - 1) downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_delay_cfg_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type Taps_t is array (0 to 1) of std_logic_vector(Width_g - 1 downto 0);

    type TwoProcess_r is record
        Taps : Taps_t;
        Data : std_logic_vector(Width_g - 1 downto 0);
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Taps_t) return Taps_t is
        variable Result_v : Taps_t;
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
            Taps => tmrVote(Regs(0).Taps, Regs(1).Taps, Regs(2).Taps),
            Data => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1) := (others => (Taps => (others => (others => '0')), Data => (others => '0')));
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Memory output
    signal MemOut : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0) := (others => (others => '0'));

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
        report "osh_base_delay_cfg_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** RAM for delays above 3 ***
    g_ram : if MaxDelay_g > 3 generate
        type Addr_r is record
            WrAddr : std_logic_vector(log2ceil(MaxDelay_g) - 1 downto 0);
            RdAddr : std_logic_vector(log2ceil(MaxDelay_g) - 1 downto 0);
        end record;

        type Addr_t is array (natural range <>) of Addr_r;

        function vote (
            Regs   : Addr_t;
            Bypass : std_logic) return Addr_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                WrAddr => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
                RdAddr => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal ra      : Addr_t(0 to RegCopies_c - 1) := (others => (WrAddr => (others => '0'), RdAddr => (others => '0')));
        signal ra_vote : Addr_t(Tmr_g'range);
        signal ra_next : Addr_t(Tmr_g'range);

        signal WrAddr : tmr_slv_t(Tmr_g'range)(log2ceil(MaxDelay_g) - 1 downto 0);
        signal RdAddr : tmr_slv_t(Tmr_g'range)(log2ceil(MaxDelay_g) - 1 downto 0);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of ra, ra_vote, ra_next : signal is Keep_c;
        attribute preserve of ra : signal is Keep_c;
        attribute dont_merge of ra : signal is Keep_c;
        attribute syn_preserve of ra : signal is KeepInt_c;
        attribute syn_keep of ra_vote, ra_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            ra_vote(copy) <= vote(ra, Bypass(copy));

            p_addr : process (all) is
                variable c, v     : Addr_r;
                variable RdAddr_v : std_logic_vector(log2ceil(MaxDelay_g+1)-1 downto 0);
            begin
                c        := ra_vote(copy);
                v        := c;
                RdAddr_v := std_logic_vector(unsigned(c.WrAddr) - unsigned(Delay(copy)) + 3);

                if In_Valid(copy) = '1' then
                    v.WrAddr := std_logic_vector(unsigned(c.WrAddr) + 1);
                    v.RdAddr := RdAddr_v(log2ceil(MaxDelay_g) - 1 downto 0);
                end if;

                ra_next(copy) <= v;
            end process;

            WrAddr(copy) <= ra_vote(copy).WrAddr;
            RdAddr(copy) <= ra_vote(copy).RdAddr;

        end generate;

        g_reg : for i in ra'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    ra(i) <= ra_next(Src_c);
                    if Rst(Src_c) = '1' then
                        ra(i).WrAddr <= (others => '0');
                        ra(i).RdAddr <= (others => '0');
                    end if;
                end if;
            end process;

        end generate;

        i_bram : entity work.osh_base_ram_sdp_core
            generic map (
                Depth_g       => 2**log2ceil(MaxDelay_g),
                Width_g       => Width_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk     => Clk,
                Wr_Addr => WrAddr,
                Wr_Ena  => In_Valid,
                Wr_Data => In_Data,
                Rd_Addr => RdAddr,
                Rd_Ena  => In_Valid,
                Rd_Data => MemOut
            );

    end generate;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Registers for short delays and output register ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            if In_Valid(copy) = '1' then
                v.Taps(0) := In_Data(copy);
                v.Taps(1) := c.Taps(0);

                case fromUslv(Delay(copy)) is
                    when 1 => v.Data := In_Data(copy);
                    when 2 => v.Data := c.Taps(0);
                    when 3 => v.Data := c.Taps(1);
                    when others => v.Data := MemOut(copy);
                end case;

            end if;

            r_next(copy) <= v;
        end process;

        -- *** Output ***
        g_supportzero : if SupportZero_g generate
            Out_Data(copy) <= r_vote(copy).Data when fromUslv(Delay(copy)) /= 0 else In_Data(copy);
        end generate;

        g_nozero : if not SupportZero_g generate
            Out_Data(copy) <= r_vote(copy).Data;
        end generate;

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
                    r(i).Data <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

end architecture;
