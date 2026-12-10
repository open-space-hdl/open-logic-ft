---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic synchronous FIFO. It  has optional level- and
-- almost-full/empty ports.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_fifo_sync.md
--
-- Note: The link points to the documentation of the latest release. If you
--       use an older version, the documentation might not match the code.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.olo_base_pkg_math.all;
    use work.olo_base_pkg_attribute.all;
    use work.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity olo_base_fifo_sync is
    generic (
        Width_g         : positive;
        Depth_g         : positive;
        AlmFullOn_g     : boolean   := false;
        AlmFullLevel_g  : natural   := 0;
        AlmEmptyOn_g    : boolean   := false;
        AlmEmptyLevel_g : natural   := 0;
        RamStyle_g      : string    := "auto";
        RamBehavior_g   : string    := "RBW";
        ReadyRstState_g : std_logic := '1';
        AsyncReset_g    : boolean   := false;
        ResetAll_g      : boolean   := false;
        Tmr_g           : boolean   := false
    );
    port (
        -- Control Ports
        Clk           : in    std_logic;
        Rst           : in    std_logic;
        -- Input Data
        In_Data       : in    std_logic_vector(Width_g - 1 downto 0);
        In_Valid      : in    std_logic := '1';
        In_Ready      : out   std_logic;
        In_Level      : out   std_logic_vector(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Output Data
        Out_Data      : out   std_logic_vector(Width_g - 1 downto 0);
        Out_Valid     : out   std_logic;
        Out_Ready     : in    std_logic := '1';
        Out_Level     : out   std_logic_vector(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Status
        Full          : out   std_logic;
        AlmFull       : out   std_logic;
        Empty         : out   std_logic;
        AlmEmpty      : out   std_logic
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of olo_base_fifo_sync is

    type TwoProcess_r is record
        WrLevel : std_logic_vector(In_Level'range);
        RdLevel : std_logic_vector(Out_Level'range);
        RdUp    : std_logic;
        WrDown  : std_logic;
        WrAddr  : std_logic_vector(log2ceil(Depth_g) - 1 downto 0);
        RdAddr  : std_logic_vector(log2ceil(Depth_g) - 1 downto 0);
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        WrLevel => (others => '0'),
        RdLevel => (others => '0'),
        RdUp    => '0',
        WrDown  => '0',
        WrAddr  => (others => '0'),
        RdAddr  => (others => '0')
    );

    signal r, r_next : TwoProcess_r;

    signal RamWr     : std_logic;
    signal RamRdAddr : std_logic_vector(log2ceil(Depth_g) - 1 downto 0);

begin

    p_comb : process (all) is
        variable v : TwoProcess_r;
    begin
        -- hold variables stable
        v := r;

        -- Write side
        v.RdUp := '0';
        RamWr  <= '0';
        if unsigned(r.WrLevel) /= Depth_g and In_Valid = '1' then
            if unsigned(r.WrAddr) /= Depth_g - 1 then
                v.WrAddr := std_logic_vector(unsigned(r.WrAddr) + 1);
            else
                v.WrAddr := (others => '0');
            end if;
            RamWr  <= '1';
            v.RdUp := '1';
            if r.WrDown = '0' then
                v.WrLevel := std_logic_vector(unsigned(r.WrLevel) + 1);
            end if;
        elsif r.WrDown = '1' then
            v.WrLevel := std_logic_vector(unsigned(r.WrLevel) - 1);
        end if;

        -- Write side status
        if unsigned(r.WrLevel) = Depth_g then
            In_Ready <= '0';
            Full     <= '1';
        else
            In_Ready <= '1';
            Full     <= '0';
        end if;
        -- Artificially keep InRdy low during reset if required
        if (ReadyRstState_g = '0') and (Rst = '1') then
            In_Ready <= '0';
        end if;

        if AlmFullOn_g and unsigned(r.WrLevel) >= AlmFullLevel_g then
            AlmFull <= '1';
        else
            AlmFull <= '0';
        end if;

        -- Read side
        v.WrDown := '0';
        if unsigned(r.RdLevel) /= 0 and Out_Ready = '1' then
            if unsigned(r.RdAddr) /= Depth_g - 1 then
                v.RdAddr := std_logic_vector(unsigned(r.RdAddr) + 1);
            else
                v.RdAddr := (others => '0');
            end if;
            v.WrDown := '1';
            if r.RdUp = '0' then
                v.RdLevel := std_logic_vector(unsigned(r.RdLevel) - 1);
            end if;
        elsif r.RdUp = '1' then
            v.RdLevel := std_logic_vector(unsigned(r.RdLevel) + 1);
        end if;
        RamRdAddr <= v.RdAddr;

        -- Read side status
        if unsigned(r.RdLevel) > 0 then
            Out_Valid <= '1';
            Empty     <= '0';
        else
            Out_Valid <= '0';
            Empty     <= '1';
        end if;

        if AlmEmptyOn_g and unsigned(r.RdLevel) <= AlmEmptyLevel_g then
            AlmEmpty <= '1';
        else
            AlmEmpty <= '0';
        end if;

        -- Assign signal
        r_next <= v;

    end process;

    -- Synchronous Outputs
    Out_Level <= r.RdLevel;
    In_Level  <= r.WrLevel;

    -- *** Sequential Process ***
    -- Every register is reset, so ResetAll_g has no effect.
    g_reg : if not Tmr_g generate

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst = '1' then
                r <= TwoProcessRst_c;
            elsif rising_edge(Clk) then
                r <= r_next;
                if not AsyncReset_g and Rst = '1' then
                    r <= TwoProcessRst_c;
                end if;
            end if;
        end process;

    end generate;

    -- *** Sequential Process, local TMR ***
    -- Three copies of the registers, each loading the next value computed from the voted value
    g_reg_tmr : if Tmr_g generate

        type TwoProcessTmr_t is array (0 to 2) of TwoProcess_r;

        function majority (a, b, c : TwoProcess_r) return TwoProcess_r is
        begin
            return (
                WrLevel => majority(a.WrLevel, b.WrLevel, c.WrLevel),
                RdLevel => majority(a.RdLevel, b.RdLevel, c.RdLevel),
                RdUp    => majority(a.RdUp, b.RdUp, c.RdUp),
                WrDown  => majority(a.WrDown, b.WrDown, c.WrDown),
                WrAddr  => majority(a.WrAddr, b.WrAddr, c.WrAddr),
                RdAddr  => majority(a.RdAddr, b.RdAddr, c.RdAddr)
            );
        end function;

        signal RegCopies : TwoProcessTmr_t;

        -- Synthesis attributes - keep the copies apart, no automatic TMR of the copies
        attribute syn_preserve of RegCopies     : signal is SynPreserve_SuppressChanges_c;
        attribute dont_touch of RegCopies       : signal is DontTouch_SuppressChanges_c;
        attribute preserve of RegCopies         : signal is Preserve_SuppressChanges_c;
        attribute dont_merge of RegCopies       : signal is DontMerge_SuppressChanges_c;
        attribute syn_radhardlevel of RegCopies : signal is SynRadhardlevel_None_c;

    begin

        g_copy : for i in 0 to 2 generate
            -- Reset of the copy (own net, so that a testbench can upset a single copy)
            signal CopyRst : std_logic;
        begin

            CopyRst <= Rst;

            p_seq : process (Clk, CopyRst) is
            begin
                if AsyncReset_g and CopyRst = '1' then
                    RegCopies(i) <= TwoProcessRst_c;
                elsif rising_edge(Clk) then
                    RegCopies(i) <= r_next;
                    if not AsyncReset_g and CopyRst = '1' then
                        RegCopies(i) <= TwoProcessRst_c;
                    end if;
                end if;
            end process;

        end generate;

        r <= majority(RegCopies(0), RegCopies(1), RegCopies(2));

    end generate;

    -- The RAM has no register that the reset and TMR generics change here: its read data registers are memory and
    -- Rd_Valid is not used (its register is removed by synthesis).
    i_ram : entity work.olo_base_ram_sdp
        generic map (
            Depth_g         => Depth_g,
            Width_g         => Width_g,
            RamStyle_g      => RamStyle_g,
            RamBehavior_g   => RamBehavior_g
        )
        port map (
            Clk         => Clk,
            Wr_Addr     => r.WrAddr,
            Wr_Ena      => RamWr,
            Wr_Data     => In_Data,
            Rd_Addr     => RamRdAddr,
            Rd_Data     => Out_Data
        );

end architecture;
