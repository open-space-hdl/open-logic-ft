---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler, Switzerland
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library vunit_lib;
    context vunit_lib.vunit_context;
    context vunit_lib.com_context;
    context vunit_lib.vc_context;

library olo;
    use olo.osh_base_pkg_math.all;
    use olo.osh_base_pkg_logic.all;
    use olo.osh_axi_pkg_protocol.all;

library work;
    use work.olo_test_pkg_axi.all;
    use work.olo_test_axi_slave_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
-- vunit: run_all_in_same_sim
entity osh_axi_master_full_tb is
    generic (
        AxiAddrWidth_g              : natural range 12 to 64  := 32;
        AxiDataWidth_g              : natural range 8 to 1024 := 32;
        UserDataWidth_g             : natural                 := 16;
        AxiMaxBeats_g               : natural range 1 to 256  := 32;
        ImplRead_g                  : boolean                 := true;
        ImplWrite_g                 : boolean                 := true;
        RamBehavior_g               : string                  := "RBW";
        UserTransactionSizeBits_g   : natural                 := 10;
        -- Direction of the first commands after the power-up (test FirstCommands)
        ReadFirst_g                 : boolean                 := false;
        runner_cfg                  : string
    );
end entity;

architecture sim of osh_axi_master_full_tb is

    -----------------------------------------------------------------------------------------------
    -- Fixed Generics
    -----------------------------------------------------------------------------------------------
    constant DataFifoDepth_c          : natural := 16;
    constant AxiMaxOpenTransactions_c : natural := 2;

    -----------------------------------------------------------------------------------------------
    -- AXI Definition
    -----------------------------------------------------------------------------------------------
    constant ByteWidth_c : integer := AxiDataWidth_g/8;

    subtype IdRange_c   is natural range -1 downto 0;
    subtype AddrRange_c is natural range AxiAddrWidth_g-1 downto 0;
    subtype UserRange_c is natural range 1 downto 0;
    subtype DataRange_c is natural range AxiDataWidth_g-1 downto 0;
    subtype ByteRange_c is natural range ByteWidth_c-1 downto 0;

    signal AxiMs : axi_ms_t (ar_id(IdRange_c), aw_id(IdRange_c),
                              ar_addr(AddrRange_c), aw_addr(AddrRange_c),
                              ar_user(UserRange_c), aw_user(UserRange_c), w_user(UserRange_c),
                              w_data(DataRange_c),
                              w_strb(ByteRange_c));

    signal AxiSm : axi_sm_t (r_id(IdRange_c), b_id(IdRange_c),
                              r_user(UserRange_c), b_user(UserRange_c),
                              r_data(DataRange_c));

    -----------------------------------------------------------------------------------------------
    -- Constants
    -----------------------------------------------------------------------------------------------
    subtype CmdAddrRange_c is natural range AxiAddrWidth_g-1 downto 0;
    subtype CmdSizeRange_c is natural range UserTransactionSizeBits_g+CmdAddrRange_c'high downto CmdAddrRange_c'high+1;
    constant CmdLowLat_c : natural := CmdSizeRange_c'high+1;
    constant CmdFixed_c  : natural := CmdLowLat_c+1;

    constant UserBytes_c  : natural := UserDataWidth_g/8;
    constant AxiBytes_c   : natural := AxiDataWidth_g/8;
    -- Step of the offset and size loops: every value up to 64-bit data, a sample for wider data
    constant LoopStep_c   : natural := maximum(1, AxiBytes_c/8);
    -- Commands of SplitBeats_c AXI beats are split into at least two bursts (at AxiMaxBeats_g or at 4 KB)
    constant SplitBeats_c : natural := minimum(AxiMaxBeats_g, 4096/AxiBytes_c)+2;

    -- FIXED bursts (CmdWr_Fixed, CmdRd_Fixed): at most 16 beats (AXI4); command sizes 1, B, B + 1 and 100 x B + 3 bytes
    constant FixedMaxBeats_c : natural                := minimum(AxiMaxBeats_g, 16);
    constant FixedLong_c     : natural                := minimum(100*AxiBytes_c+3, 2**UserTransactionSizeBits_g-1);
    constant FixedSizes_c    : integer_vector(0 to 3) := (1, AxiBytes_c, AxiBytes_c+1, FixedLong_c);

    -- First commands after the power-up: a single byte, an unaligned burst, a FIXED burst and the largest command
    -- (up to 10 size bits)
    constant FirstCmds_c : natural := choose(UserTransactionSizeBits_g <= 10, 4, 3);

    -----------------------------------------------------------------------------------------------
    -- TB Defnitions
    -----------------------------------------------------------------------------------------------
    constant Clk_Frequency_c : real := 100.0e6;
    constant Clk_Period_c    : time := (1 sec) / Clk_Frequency_c;

    type Response_t is (RespSuccess, RespError);

    -----------------------------------------------------------------------------------------------
    -- Interface Signals
    -----------------------------------------------------------------------------------------------
    -- Contral Sginal
    signal Clk          : std_logic := '0';
    signal Rst          : std_logic := '0';
    -- Write Command Interface
    signal CmdWr_Addr   : std_logic_vector(AxiAddrWidth_g - 1 downto 0)            := (others => '0');
    signal CmdWr_Size   : std_logic_vector(UserTransactionSizeBits_g - 1 downto 0) := (others => '0');
    signal CmdWr_LowLat : std_logic                                                := '0';
    signal CmdWr_Fixed  : std_logic                                                := '0';
    signal CmdWr_Valid  : std_logic                                                := '0';
    signal CmdWr_Ready  : std_logic;
    -- Read Command Interface
    signal CmdRd_Addr   : std_logic_vector(AxiAddrWidth_g - 1 downto 0)            := (others => '0');
    signal CmdRd_Size   : std_logic_vector(UserTransactionSizeBits_g - 1 downto 0) := (others => '0');
    signal CmdRd_LowLat : std_logic                                                := '0';
    signal CmdRd_Fixed  : std_logic                                                := '0';
    signal CmdRd_Valid  : std_logic                                                := '0';
    signal CmdRd_Ready  : std_logic;
    -- Write Data
    signal Wr_Data      : std_logic_vector(UserDataWidth_g - 1 downto 0) := (others => '0');
    signal Wr_Valid     : std_logic                                      := '0';
    signal Wr_Ready     : std_logic;
    -- Read Data
    signal Rd_Data      : std_logic_vector(UserDataWidth_g - 1 downto 0);
    signal Rd_Valid     : std_logic;
    signal Rd_Ready     : std_logic;
    signal Rd_Last      : std_logic;
    -- Response
    signal Wr_Done      : std_logic;
    signal Wr_Error     : std_logic;
    signal Wr_ErrorResp : std_logic_vector(1 downto 0);
    signal Rd_Done      : std_logic;
    signal Rd_Error     : std_logic;
    signal Rd_ErrorResp : std_logic_vector(1 downto 0);

    -- User write beats taken since the reset
    signal WrBeatCnt : natural := 0;

    -----------------------------------------------------------------------------------------------
    -- TB Defnitions
    -----------------------------------------------------------------------------------------------

    -- *** Verification Compnents ***
    constant AxiSlave_c     : olo_test_axi_slave_t := new_olo_test_axi_slave (
        data_width => AxiDataWidth_g,
        addr_width => AxiAddrWidth_g,
        id_width => 0
    );
    constant RdDataSlave_c  : axi_stream_slave_t   := new_axi_stream_slave (
        data_length => UserDataWidth_g,
        stall_config => new_stall_config(0.0, 0, 0)
    );
    constant WrCmdMaster_c  : axi_stream_master_t  := new_axi_stream_master (
        data_length => AxiAddrWidth_g+UserTransactionSizeBits_g+2,
        stall_config => new_stall_config(0.0, 0, 0)
    );
    constant RdCmdMaster_c  : axi_stream_master_t  := new_axi_stream_master (
        data_length => AxiAddrWidth_g+UserTransactionSizeBits_g+2,
        stall_config => new_stall_config(0.0, 0, 0)
    );
    constant WrDataMaster_c : axi_stream_master_t  := new_axi_stream_master (
        data_length => UserDataWidth_g,
        stall_config => new_stall_config(0.0, 0, 0)
    );

    -- Apply a Command
    procedure pushCommand (
        signal net : inout network_t;
        CmdMaster  : axi_stream_master_t;
        CmdAddr    : unsigned;
        CmdSize    : integer;
        CmdLowLat  : std_logic := '0';
        CmdFixed   : std_logic := '0') is
        variable TData_v : std_logic_vector(CmdFixed_c downto 0);
    begin
        TData_v(CmdAddrRange_c) := std_logic_vector(resize(CmdAddr, AxiAddrWidth_g));
        TData_v(CmdSizeRange_c) := toUslv(CmdSize, UserTransactionSizeBits_g);
        TData_v(CmdLowLat_c)    := CmdLowLat;
        TData_v(CmdFixed_c)     := CmdFixed;
        push_axi_stream(net, CmdMaster, TData_v);
    end procedure;

    -- Apply Write Data
    procedure pushWrData (
        signal net : inout network_t;
        startValue : unsigned;
        increment  : natural := 1;
        beats      : natural := 1) is
        variable Data_v : unsigned(UserDataWidth_g-1 downto 0);
    begin
        Data_v := resize(startValue, UserDataWidth_g);

        -- Loop through data beats
        for i in 0 to beats-1 loop
            push_axi_stream(net, WrDataMaster_c, std_logic_vector(Data_v));
            Data_v := Data_v + increment;
        end loop;

    end procedure;

    -- Check REad DAta
    -- lastBytes > 0: the last word holds lastBytes bytes of the command, its other bytes are the zero padding of the
    -- AXI slave (dataAsVectorAligned)
    procedure expectRdData (
        signal net : inout network_t;
        startValue : unsigned;
        increment  : natural := 1;
        beats      : natural := 1;
        lastBytes  : natural := 0) is
        variable Data_v  : unsigned(UserDataWidth_g-1 downto 0);
        variable Check_v : unsigned(UserDataWidth_g-1 downto 0);
        variable Last_v  : std_logic := '0';
    begin
        Data_v := resize(startValue, UserDataWidth_g);

        -- Loop through beats
        for i in 0 to beats-1 loop
            Check_v := Data_v;
            -- Last is set on the last beat
            if i = beats-1 then
                Last_v := '1';
                if lastBytes > 0 then
                    Check_v(Check_v'high downto lastBytes*8) := (others => '0');
                end if;
            end if;
            check_axi_stream(net, RdDataSlave_c, std_logic_vector(Check_v), blocking => false, tlast => Last_v, msg => "RdData " & integer'image(i));
            Data_v := Data_v + increment;
        end loop;

    end procedure;

    -- Expect Write Response (Code: expected Wr_ErrorResp of a failed command)
    procedure expectWrResponse (
        Response : Response_t;
        Code     : std_logic_vector(1 downto 0) := AxiResp_SlvErr_c) is
    begin
        wait until rising_edge(Clk) and ((Wr_Done = '1') or (Wr_Error = '1'));
        if Response = RespSuccess then
            check_equal(Wr_Error, '0', "Wrong Wr_Error");
            check_equal(Wr_Done, '1', "Wrong Wr_Done");
            check_equal(Wr_ErrorResp, AxiResp_Okay_c, "Wrong Wr_ErrorResp");
        else
            check_equal(Wr_Error, '1', "Wrong Wr_Error");
            check_equal(Wr_Done, '0', "Wrong Wr_Done");
            check_equal(Wr_ErrorResp, Code, "Wrong Wr_ErrorResp");
        end if;
    end procedure;

    -- Expect Read Response (Code: expected Rd_ErrorResp of a failed command)
    procedure expectRdResponse (
        Response : Response_t;
        Code     : std_logic_vector(1 downto 0) := AxiResp_SlvErr_c) is
    begin
        wait until rising_edge(Clk) and ((Rd_Done = '1') or (Rd_Error = '1'));
        if Response = RespSuccess then
            check_equal(Rd_Error, '0', "Wrong Rd_Error");
            check_equal(Rd_Done, '1', "Wrong Rd_Done");
            check_equal(Rd_ErrorResp, AxiResp_Okay_c, "Wrong Rd_ErrorResp");
        else
            check_equal(Rd_Error, '1', "Wrong Rd_Error");
            check_equal(Rd_Done, '0', "Wrong Rd_Done");
            check_equal(Rd_ErrorResp, Code, "Wrong Rd_ErrorResp");
        end if;
    end procedure;

    -- Cut off intra-word bits from the address
    function axiWordAddr (address : unsigned) return unsigned is
        variable Address_v : unsigned(AxiAddrWidth_g-1 downto 0) := address;
    begin
        Address_v(log2(AxiBytes_c)-1 downto 0) := (others => '0');
        return Address_v;
    end function;

    -- Start address of the AXI data of a command: a FIXED command starts at the AXI word of its address
    function cmdAxiAddr (
        address : unsigned;
        fixed   : boolean) return unsigned is
    begin
        if fixed then
            return axiWordAddr(address);
        end if;
        return resize(address, AxiAddrWidth_g);
    end function;

    -- Convert counter data to a continuous vector (as required by the olo_test_axi_slave_vc)
    function dataAsVector (
        startValue      : unsigned;
        increment       : natural               := 1;
        beats           : natural               := 1) return unsigned is
        variable Vector_v : unsigned(beats*UserDataWidth_g-1 downto 0) := (others => '0');
        variable Data_v   : unsigned(UserDataWidth_g-1 downto 0)       := startValue;
    begin

        -- Loop through beats
        for i in 0 to beats-1 loop
            Vector_v((i+1)*UserDataWidth_g-1 downto i*UserDataWidth_g) := Data_v;
            Data_v                                                     := Data_v + increment;
        end loop;

        return Vector_v;
    end function;

    -- convert coutner data to a AXI aligned vector (as required by the olo_test_axi_slave_vc)
    -- The vector contains all AXI transactions (including bytes prior and after the addressed range)
    function dataAsVectorAligned (
        address         : unsigned;
        startValue      : unsigned;
        increment       : natural               := 1;
        bytes           : natural               := 1) return unsigned is
        -- constants
        constant Beats_c        : natural  := (bytes+UserBytes_c-1)/UserBytes_c;
        constant PrependBytes_c : natural  := to_integer(address(log2(AxiBytes_c)-1 downto 0));
        constant DataVector_c   : unsigned := dataAsVector(startValue, increment, Beats_c);
        constant AppendBytes_c  : natural  := (AxiBytes_c-((bytes+PrependBytes_c) mod AxiBytes_c)) mod AxiBytes_c;

        -- Variables
        variable Out_v : unsigned(bytes*8+PrependBytes_c*8+AppendBytes_c*8-1 downto 0) := (others => '0');
    begin
        Out_v := unsigned(zerosVector(AppendBytes_c*8)) & DataVector_c(8*bytes-1 downto 0) & unsigned(zerosVector(PrependBytes_c*8));
        return Out_v;
    end function;

    -- Generate strobes aligned with DataAsVectorAligned()
    function strbAsVectorAligned (
        address         : unsigned;
        bytes           : natural) return std_logic_vector is
        -- Constants
        constant PrependBytes_c : natural := to_integer(address(log2(AxiBytes_c)-1 downto 0));
        constant AppendBytes_c  : natural := (AxiBytes_c-((bytes+PrependBytes_c) mod AxiBytes_c)) mod AxiBytes_c;

        -- Variables
        variable Strb_v : std_logic_vector(bytes+PrependBytes_c+AppendBytes_c-1 downto 0) := (others => '1');
    begin
        Strb_v(PrependBytes_c-1 downto 0)                      := (others => '0');
        Strb_v(Strb_v'high downto Strb_v'length-AppendBytes_c) := (others => '0');
        return Strb_v;
    end function;

    -- Expect the AXI transactions of a write, split into bursts of at most AxiMaxBeats_g beats within 4 KB
    -- The B responses of the bursts errBurst and errBurst2 (0 = first, -1 = none) are errCode and errCode2.
    -- fixed: FIXED bursts of at most FixedMaxBeats_c beats at the AXI word of address, not split at 4 KB
    procedure expectAxiWrite (
        signal net : inout network_t;
        address    : unsigned;
        startValue : unsigned;
        bytes      : natural;
        delay      : time                         := 0 ns;
        beatDelay  : time                         := 0 ns;
        errBurst   : integer                      := -1;
        errCode    : std_logic_vector(1 downto 0) := AxiResp_SlvErr_c;
        errBurst2  : integer                      := -1;
        errCode2   : std_logic_vector(1 downto 0) := AxiResp_SlvErr_c;
        fixed      : boolean                      := false;
        awDelay    : time                         := 0 ns) is -- AW ready delay of the first burst
        constant Addr_c     : unsigned         := cmdAxiAddr(address, fixed);
        constant AxiBeats_c : natural          := to_integer(axiWordAddr(Addr_c+bytes-1)-axiWordAddr(Addr_c))/AxiBytes_c+1;
        constant Data_c     : unsigned         := dataAsVectorAligned(Addr_c, startValue, bytes => bytes);
        constant Strb_c     : std_logic_vector := strbAsVectorAligned(Addr_c, bytes);
        variable Beat_v     : natural          := 0;
        variable Beats_v    : natural;
        variable Burst_v    : natural          := 0;
        variable Resp_v     : std_logic_vector(1 downto 0);
        variable To4k_v     : natural;
        variable BurstAdr_v : unsigned(AxiAddrWidth_g-1 downto 0);
        variable AwDelay_v  : time;
    begin

        -- loop through bursts
        while Beat_v < AxiBeats_c loop
            if Burst_v = 0 then
                AwDelay_v := awDelay;
            else
                AwDelay_v := 0 ns;
            end if;
            if fixed then
                Beats_v := minimum(AxiBeats_c-Beat_v, FixedMaxBeats_c);
                expect_aw (net, AxiSlave_c, Addr_c, len => Beats_v, burst => AxiBurst_Fixed_c, delay => AwDelay_v);
            else
                -- AXI bursts must not cross a 4 KB boundary
                BurstAdr_v := axiWordAddr(Addr_c)+Beat_v*AxiBytes_c;
                To4k_v     := (4096 - to_integer(BurstAdr_v(11 downto 0)))/AxiBytes_c;
                Beats_v    := minimum(minimum(AxiBeats_c-Beat_v, AxiMaxBeats_g), To4k_v);
                expect_aw (net, AxiSlave_c, BurstAdr_v, len => Beats_v, burst => AxiBurst_Incr_c, delay => AwDelay_v);
            end if;
            expect_w_arbitrary (net, AxiSlave_c, Beats_v,
                                resize(shift_right(Data_c, Beat_v*AxiDataWidth_g), Beats_v*AxiDataWidth_g),
                                std_logic_vector(resize(shift_right(unsigned(Strb_c), Beat_v*AxiBytes_c), Beats_v*AxiBytes_c)),
                                delay => delay, beat_delay => beatDelay);
            Resp_v := AxiResp_Okay_c;
            if Burst_v = errBurst then
                Resp_v := errCode;
            elsif Burst_v = errBurst2 then
                Resp_v := errCode2;
            end if;
            push_b(net, AxiSlave_c, resp => Resp_v);
            Beat_v  := Beat_v + Beats_v;
            Burst_v := Burst_v + 1;
        end loop;

    end procedure;

    -- Push the AXI transactions of a read, split into bursts of at most AxiMaxBeats_g beats within 4 KB
    -- The AXI beats errBeat and errBeat2 of the transfer (0 = first, -1 = none, in different bursts) respond with
    -- errCode and errCode2.
    -- fixed: FIXED bursts of at most FixedMaxBeats_c beats at the AXI word of address, not split at 4 KB
    procedure pushAxiRead (
        signal net : inout network_t;
        address    : unsigned;
        startValue : unsigned;
        bytes      : natural;
        errBeat    : integer                      := -1;
        errCode    : std_logic_vector(1 downto 0) := AxiResp_SlvErr_c;
        errBeat2   : integer                      := -1;
        errCode2   : std_logic_vector(1 downto 0) := AxiResp_SlvErr_c;
        fixed      : boolean                      := false) is
        constant Addr_c     : unsigned := cmdAxiAddr(address, fixed);
        constant AxiBeats_c : natural  := to_integer(axiWordAddr(Addr_c+bytes-1)-axiWordAddr(Addr_c))/AxiBytes_c+1;
        constant Data_c     : unsigned := dataAsVectorAligned(Addr_c, startValue, bytes => bytes);
        variable Beat_v     : natural  := 0;
        variable Beats_v    : natural;
        variable Code_v     : std_logic_vector(1 downto 0);
        variable ErrBeat_v  : integer;
        variable To4k_v     : natural;
        variable BurstAdr_v : unsigned(AxiAddrWidth_g-1 downto 0);
    begin

        -- loop through bursts
        while Beat_v < AxiBeats_c loop
            if fixed then
                BurstAdr_v := Addr_c;
                Beats_v    := minimum(AxiBeats_c-Beat_v, FixedMaxBeats_c);
            else
                -- AXI bursts must not cross a 4 KB boundary
                BurstAdr_v := axiWordAddr(Addr_c)+Beat_v*AxiBytes_c;
                To4k_v     := (4096 - to_integer(BurstAdr_v(11 downto 0)))/AxiBytes_c;
                Beats_v    := minimum(minimum(AxiBeats_c-Beat_v, AxiMaxBeats_g), To4k_v);
            end if;
            Code_v    := AxiResp_Okay_c;
            ErrBeat_v := -1;
            if errBeat >= Beat_v and errBeat < Beat_v+Beats_v then
                Code_v    := errCode;
                ErrBeat_v := errBeat-Beat_v;
                check(errBeat2 < Beat_v or errBeat2 >= Beat_v+Beats_v, "pushAxiRead: both errors in one burst");
            elsif errBeat2 >= Beat_v and errBeat2 < Beat_v+Beats_v then
                Code_v    := errCode2;
                ErrBeat_v := errBeat2-Beat_v;
            end if;
            expect_ar (net, AxiSlave_c, BurstAdr_v, len => Beats_v, burst => choose(fixed, AxiBurst_Fixed_c, AxiBurst_Incr_c));
            push_r_arbitrary (net, AxiSlave_c, Beats_v, resize(shift_right(Data_c, Beat_v*AxiDataWidth_g), Beats_v*AxiDataWidth_g),
                              error_code => Code_v, error_beat => ErrBeat_v);
            Beat_v := Beat_v + Beats_v;
        end loop;

    end procedure;

begin

    -----------------------------------------------------------------------------------------------
    -- TB Control
    -----------------------------------------------------------------------------------------------
    test_runner_watchdog(runner, 1 ms);

    p_control : process is
        variable Addr_v      : unsigned(AxiAddrWidth_g -1 downto 0);
        variable Data_v      : unsigned(UserDataWidth_g-1 downto 0);
        variable UserBeats_v : natural;
        variable DataBytes_v : natural;
        variable Undefined_v : std_logic_vector(3 downto 0);
        variable Reads_v     : boolean;
        variable Fixed_v     : std_logic;
        variable LowLat_v    : std_logic;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop

            -- Reset
            wait until rising_edge(Clk);
            Rst <= '1';
            wait for 1 us;
            wait until rising_edge(Clk);
            Rst <= '0';
            wait until rising_edge(Clk);

            -- *** First commands after the power-up ***
            -- Only the first test of a simulation finds the registers of the master as after the power-up, so this
            -- test comes first. ReadFirst_g selects the direction of the first commands. The configurations
            -- ieee_warnings-* enable the IEEE warnings, and their post check fails on a numeric_std metavalue warning
            -- after the marker: no register may be converted while it is undefined (until the first command of its
            -- direction). The metavalue of Undefined_v before the marker shows that the warnings are enabled.
            if run("FirstCommands") then
                check_equal(to_integer(unsigned(Undefined_v)), 0, "IEEE warning control");
                report "OLO_IEEE_CHECK_START";
                wait for 1 us;

                for Phase in 0 to 1 loop
                    Reads_v := (Phase = 1) xor ReadFirst_g;
                    if (Reads_v and ImplRead_g) or ((not Reads_v) and ImplWrite_g) then

                        -- Commands back to back
                        for Cmd in 0 to FirstCmds_c-1 loop
                            Fixed_v  := choose(Cmd = 2, '1', '0');
                            LowLat_v := choose(Cmd = 3, '1', '0'); -- the largest command does not fit into the FIFO

                            case Cmd is
                                when 0 =>
                                    Addr_v      := resize(x"0801", AxiAddrWidth_g);
                                    DataBytes_v := 1;
                                when 1 =>
                                    Addr_v      := resize(x"0903", AxiAddrWidth_g);
                                    DataBytes_v := 3*AxiBytes_c+1;
                                when 2 =>
                                    Addr_v      := resize(x"0A05", AxiAddrWidth_g);
                                    DataBytes_v := AxiBytes_c+1;
                                when others =>
                                    Addr_v      := resize(x"2000", AxiAddrWidth_g);
                                    DataBytes_v := 2**UserTransactionSizeBits_g-1;
                            end case;

                            Data_v      := resize(x"10"+16*Cmd+64*Phase, UserDataWidth_g);
                            UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                            if Reads_v then
                                pushAxiRead(net, Addr_v, Data_v, DataBytes_v, fixed => Fixed_v = '1');
                                pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v, CmdLowLat => LowLat_v, CmdFixed => Fixed_v);
                                expectRdData(net, Data_v, beats => UserBeats_v, lastBytes => DataBytes_v mod UserBytes_c);
                            else
                                expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, fixed => Fixed_v = '1');
                                pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v, CmdLowLat => LowLat_v, CmdFixed => Fixed_v);
                                pushWrData(net, Data_v, beats => UserBeats_v);
                            end if;
                        end loop;

                        for Cmd in 0 to FirstCmds_c-1 loop
                            if Reads_v then
                                expectRdResponse(RespSuccess);
                            else
                                expectWrResponse(RespSuccess);
                            end if;
                        end loop;

                        wait for 1 us;

                    end if;
                end loop;

            end if;

            if run("ResetValues") then
                if ImplRead_g then
                    check_equal(Rd_Valid, '0', "Rd_Valid");
                    check_equal(Rd_Done, '0', "Rd_Done");
                    check_equal(Rd_Error, '0', "Rd_Error");
                end if;
                if ImplWrite_g then
                    check_equal(Wr_Done, '0', "Wr_Done");
                    check_equal(Wr_Error, '0', "Wr_Error");
                end if;

            end if;

            -- *** A command that is valid while the reset is released is executed once ***
            -- The command source is outside the reset of the master: command A is valid during the reset and in the
            -- first clock cycle after it, command B follows. A second execution of A would take the place of B. The
            -- write data follow the reset (the master discards inputs during its reset).
            if run("CommandAtResetRelease") then
                UserBeats_v := (AxiBytes_c+UserBytes_c-1)/UserBytes_c;
                if ImplWrite_g then
                    wait until rising_edge(Clk);
                    Rst <= '1';
                    expectAxiWrite(net, resize(x"0400", AxiAddrWidth_g), resize(x"31", UserDataWidth_g), AxiBytes_c);
                    expectAxiWrite(net, resize(x"0600", AxiAddrWidth_g), resize(x"51", UserDataWidth_g), AxiBytes_c);
                    pushCommand(net, WrCmdMaster_c, resize(x"0400", AxiAddrWidth_g), AxiBytes_c);
                    wait for 1 us;
                    wait until rising_edge(Clk);
                    Rst <= '0';
                    pushWrData(net, resize(x"31", UserDataWidth_g), beats => UserBeats_v);
                    pushCommand(net, WrCmdMaster_c, resize(x"0600", AxiAddrWidth_g), AxiBytes_c);
                    pushWrData(net, resize(x"51", UserDataWidth_g), beats => UserBeats_v);
                    expectWrResponse(RespSuccess);
                    expectWrResponse(RespSuccess);
                end if;
                if ImplRead_g then
                    wait until rising_edge(Clk);
                    Rst <= '1';
                    pushAxiRead(net, resize(x"1400", AxiAddrWidth_g), resize(x"41", UserDataWidth_g), AxiBytes_c);
                    pushAxiRead(net, resize(x"1600", AxiAddrWidth_g), resize(x"61", UserDataWidth_g), AxiBytes_c);
                    pushCommand(net, RdCmdMaster_c, resize(x"1400", AxiAddrWidth_g), AxiBytes_c);
                    wait for 1 us;
                    wait until rising_edge(Clk);
                    Rst <= '0';
                    pushCommand(net, RdCmdMaster_c, resize(x"1600", AxiAddrWidth_g), AxiBytes_c);
                    expectRdData(net, resize(x"41", UserDataWidth_g), beats => UserBeats_v);
                    expectRdData(net, resize(x"61", UserDataWidth_g), beats => UserBeats_v);
                    expectRdResponse(RespSuccess);
                    expectRdResponse(RespSuccess);
                end if;
            end if;

            -- *** Single Byte Writes ***
            if run("SingleByteWrites") then
                if ImplWrite_g then

                    -- Loop through different offsets / alignments
                    for addrOffs in 0 to AxiBytes_c-1 loop
                        Addr_v := resize(x"0800"+addrOffs, AxiAddrWidth_g);
                        Data_v := resize(x"10"+addrOffs, UserDataWidth_g);
                        -- Slave
                        expect_single_write(net, AxiSlave_c, axiWordAddr(Addr_v),
                            dataAsVectorAligned(Addr_v, Data_v), strb => strbAsVectorAligned(Addr_v, 1));
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, 1);
                        pushWrData(net, Data_v);
                        -- Blocking
                        expectWrResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            -- *** Single Byte Reads ***
            if run("SingleByteReads") then
                if ImplRead_g then

                    -- Loop through different offsets / alignments
                    for addrOffs in 0 to AxiBytes_c-1 loop
                        Addr_v := resize(x"1800"+addrOffs, AxiAddrWidth_g);
                        Data_v := resize(x"20"+addrOffs, UserDataWidth_g);
                        -- Slave
                        push_single_read(net, AxiSlave_c, axiWordAddr(Addr_v), dataAsVectorAligned(Addr_v, Data_v));
                        -- Master
                        pushCommand(net, RdCmdMaster_c, Addr_v, 1);
                        -- Blocking
                        expectRdResponse(RespSuccess);
                        expectRdData(net, Data_v, beats => 1);
                    end loop;

                end if;
            end if;

            -- *** Burst Writes ***
            if run("BurstWrites") then
                if ImplWrite_g then

                    -- Loop through different offsets / alignments
                    for OffsIdx in 0 to (AxiBytes_c-1)/LoopStep_c loop

                        -- Loop through transfer sizes
                        for SizeIdx in 0 to (AxiBytes_c-1)/LoopStep_c loop
                            DataBytes_v := 2*AxiBytes_c+SizeIdx*LoopStep_c;
                            Addr_v      := resize(x"0800"+OffsIdx*LoopStep_c, AxiAddrWidth_g);
                            Data_v      := resize(x"10"+DataBytes_v, UserDataWidth_g);
                            UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                            -- Slave
                            expectAxiWrite(net, Addr_v, Data_v, DataBytes_v);
                            -- Master
                            pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v);
                            pushWrData(net, Data_v, beats => UserBeats_v);
                            -- Blocking
                            expectWrResponse(RespSuccess);
                        end loop;

                    end loop;

                end if;
            end if;

            if run("BurstWritesPipelined") then
                if ImplWrite_g then

                    -- Do 3 accesses
                    for i in 0 to 2 loop
                        Addr_v      := resize(x"08FF"+i, AxiAddrWidth_g);
                        Data_v      := resize(x"10"+16*i, UserDataWidth_g);
                        DataBytes_v := 2*AxiBytes_c;
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        expectAxiWrite(net, Addr_v, Data_v, DataBytes_v);
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v);
                        pushWrData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Expect the 3 responses
                    for i in 0 to 2 loop
                        expectWrResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            if run("BurstWritesPipelinedBackpressure") then
                if ImplWrite_g then

                    -- Do 3 accesses
                    for i in 0 to 2 loop
                        Addr_v      := resize(x"08FF"+i, AxiAddrWidth_g);
                        Data_v      := resize(x"10"+16*i, UserDataWidth_g);
                        DataBytes_v := 12*AxiBytes_c;
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, delay => 200 ns, beatDelay => 100 ns);
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v);
                        pushWrData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Expect all responses
                    for i in 0 to 2 loop
                        expectWrResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            -- A write of the largest command size, 2**UserTransactionSizeBits_g-1 bytes (the user word count is a power of
            -- two and needs one bit more than the size without its low bits), then a short write: both complete (up to 10
            -- size bits)
            if run("WriteMaxSize") then
                if ImplWrite_g and UserTransactionSizeBits_g <= 10 then
                    DataBytes_v := 2**UserTransactionSizeBits_g-1;
                    UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                    Addr_v      := resize(x"10000", AxiAddrWidth_g);
                    Data_v      := resize(x"10", UserDataWidth_g);
                    expectAxiWrite(net, Addr_v, Data_v, DataBytes_v);
                    pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v, CmdLowLat => '1');
                    pushWrData(net, Data_v, beats => UserBeats_v);
                    expectWrResponse(RespSuccess);

                    -- The master is idle and completes a further command
                    wait until rising_edge(Clk);
                    check_equal(CmdWr_Ready, '1', "CmdWr_Ready after the largest command");
                    Addr_v := resize(x"0100", AxiAddrWidth_g);
                    Data_v := resize(x"55", UserDataWidth_g);
                    expect_single_write(net, AxiSlave_c, Addr_v,
                        dataAsVectorAligned(Addr_v, Data_v, bytes => AxiBytes_c), strb => strbAsVectorAligned(Addr_v, AxiBytes_c));
                    pushCommand(net, WrCmdMaster_c, Addr_v, AxiBytes_c);
                    pushWrData(net, Data_v, beats => (AxiBytes_c+UserBytes_c-1)/UserBytes_c);
                    expectWrResponse(RespSuccess);
                end if;
            end if;

            -- *** The data of a command reach osh_axi_master_simple before the command ***
            -- The slave holds back the AW of command A. osh_axi_master_simple takes command B but not C (its
            -- transaction generator waits for the AW channel with B), while the data of A, B and C flow into its data
            -- FIFO: all user data are taken before the AW handshake of A, and W carries them in command order.
            if run("DataBeforeCommand") then
                if ImplWrite_g and AxiMaxBeats_g >= 4 then
                    DataBytes_v := 4*AxiBytes_c;
                    UserBeats_v := DataBytes_v/UserBytes_c;

                    for i in 0 to 2 loop
                        Addr_v := resize(x"0A00"+i*DataBytes_v, AxiAddrWidth_g);
                        Data_v := resize(x"10"+64*i, UserDataWidth_g);
                        -- Slave
                        if i = 0 then
                            expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, awDelay => 2 us);
                        else
                            expectAxiWrite(net, Addr_v, Data_v, DataBytes_v);
                        end if;
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v);
                        pushWrData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    wait until rising_edge(Clk) and AxiMs.aw_valid = '1' and AxiSm.aw_ready = '1';
                    check_equal(WrBeatCnt, 3*UserBeats_v, "User data taken before the AW handshake of the first command");

                    for i in 0 to 2 loop
                        expectWrResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            -- *** Burst Reads ***
            if run("BurstReads") then
                if ImplRead_g then

                    -- Loop through different offsets / alignments
                    for OffsIdx in 0 to (AxiBytes_c-1)/LoopStep_c loop

                        -- Loop through transfer sizes
                        for SizeIdx in 0 to (AxiBytes_c-1)/LoopStep_c loop
                            DataBytes_v := 2*AxiBytes_c+SizeIdx*LoopStep_c;
                            Addr_v      := resize(x"1800"+OffsIdx*LoopStep_c, AxiAddrWidth_g);
                            Data_v      := resize(x"20"+DataBytes_v, UserDataWidth_g);
                            UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                            -- Slave
                            pushAxiRead(net, Addr_v, Data_v, DataBytes_v);
                            -- Master
                            pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v);
                            -- Blocking
                            expectRdResponse(RespSuccess);
                            expectRdData(net, Data_v, beats => UserBeats_v);
                        end loop;

                    end loop;

                end if;
            end if;

            if run("BurstReadsPipelined") then
                if ImplRead_g then

                    -- do 3 accesses
                    for i in 0 to 2 loop
                        Addr_v      := resize(x"08FF"+i, AxiAddrWidth_g);
                        Data_v      := resize(x"10"+16*i, UserDataWidth_g);
                        DataBytes_v := 2*AxiBytes_c;
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        pushAxiRead(net, Addr_v, Data_v, DataBytes_v);
                        -- Master
                        pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v);
                        expectRdData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Expect all responses
                    for i in 0 to 2 loop
                        expectRdResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            -- *** Response codes ***
            -- Commands of SplitBeats_c AXI beats are split into at least two bursts
            if run("Write-SlvErr") then
                if ImplWrite_g then
                    -- Slave
                    Addr_v := resize(x"0100", AxiAddrWidth_g);
                    Data_v := resize(x"10", UserDataWidth_g);
                    expectAxiWrite(net, Addr_v, Data_v, AxiBytes_c, errBurst => 0, errCode => AxiResp_SlvErr_c);
                    -- Master
                    pushCommand(net, WrCmdMaster_c, X"0100", AxiBytes_c);
                    pushWrData(net, X"10", 1, AxiBytes_c/UserBytes_c);
                    -- Blocking
                    expectWrResponse(RespError, AxiResp_SlvErr_c);
                end if;
            end if;

            if run("Write-DecErrNonLastBurst") then
                if ImplWrite_g then
                    DataBytes_v := SplitBeats_c*AxiBytes_c;
                    -- Slave
                    Addr_v := resize(x"0400", AxiAddrWidth_g);
                    Data_v := resize(x"20", UserDataWidth_g);
                    expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, errBurst => 0, errCode => AxiResp_DecErr_c);
                    -- Master
                    pushCommand(net, WrCmdMaster_c, X"0400", DataBytes_v, CmdLowLat => '1');
                    pushWrData(net, X"20", 1, DataBytes_v/UserBytes_c);
                    -- Blocking
                    expectWrResponse(RespError, AxiResp_DecErr_c);
                end if;
            end if;

            if run("Write-TwoErrors") then
                if ImplWrite_g then
                    DataBytes_v := SplitBeats_c*AxiBytes_c;
                    -- Slave: DECERR on the first burst, SLVERR on the second, the first one is reported
                    Addr_v := resize(x"0400", AxiAddrWidth_g);
                    Data_v := resize(x"30", UserDataWidth_g);
                    expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, errBurst => 0, errCode => AxiResp_DecErr_c, errBurst2 => 1, errCode2 => AxiResp_SlvErr_c);
                    -- Master
                    pushCommand(net, WrCmdMaster_c, X"0400", DataBytes_v, CmdLowLat => '1');
                    pushWrData(net, X"30", 1, DataBytes_v/UserBytes_c);
                    -- Blocking
                    expectWrResponse(RespError, AxiResp_DecErr_c);
                    -- The next write without error reports success and no code
                    Addr_v := resize(x"0100", AxiAddrWidth_g);
                    Data_v := resize(x"40", UserDataWidth_g);
                    expectAxiWrite(net, Addr_v, Data_v, AxiBytes_c);
                    pushCommand(net, WrCmdMaster_c, X"0100", AxiBytes_c);
                    pushWrData(net, X"40", 1, AxiBytes_c/UserBytes_c);
                    expectWrResponse(RespSuccess);
                end if;
            end if;

            if run("Read-SlvErrLastBeat") then
                if ImplRead_g then
                    -- Slave
                    Addr_v := resize(x"0100", AxiAddrWidth_g);
                    Data_v := resize(x"10", UserDataWidth_g);
                    pushAxiRead(net, Addr_v, Data_v, AxiBytes_c, errBeat => 0, errCode => AxiResp_SlvErr_c);
                    -- Master
                    pushCommand(net, RdCmdMaster_c, X"0100", AxiBytes_c);
                    expectRdData(net, X"10", 1, AxiBytes_c/UserBytes_c);
                    -- Blocking
                    expectRdResponse(RespError, AxiResp_SlvErr_c);
                end if;
            end if;

            if run("Read-DecErrNonLastBeat") then
                if ImplRead_g then
                    DataBytes_v := SplitBeats_c*AxiBytes_c;
                    -- Slave
                    Addr_v := resize(x"0400", AxiAddrWidth_g);
                    Data_v := resize(x"20", UserDataWidth_g);
                    pushAxiRead(net, Addr_v, Data_v, DataBytes_v, errBeat => 0, errCode => AxiResp_DecErr_c);
                    -- Master
                    pushCommand(net, RdCmdMaster_c, X"0400", DataBytes_v, CmdLowLat => '1');
                    expectRdData(net, X"20", 1, DataBytes_v/UserBytes_c);
                    -- Blocking
                    expectRdResponse(RespError, AxiResp_DecErr_c);
                end if;
            end if;

            if run("Read-TwoErrors") then
                if ImplRead_g then
                    DataBytes_v := SplitBeats_c*AxiBytes_c;
                    -- Slave: DECERR on the first beat, SLVERR on the last beat, the first one is reported
                    Addr_v := resize(x"0400", AxiAddrWidth_g);
                    Data_v := resize(x"30", UserDataWidth_g);
                    pushAxiRead(net, Addr_v, Data_v, DataBytes_v, errBeat => 0, errCode => AxiResp_DecErr_c, errBeat2 => SplitBeats_c-1);
                    -- Master
                    pushCommand(net, RdCmdMaster_c, X"0400", DataBytes_v, CmdLowLat => '1');
                    expectRdData(net, X"30", 1, DataBytes_v/UserBytes_c);
                    -- Blocking
                    expectRdResponse(RespError, AxiResp_DecErr_c);
                    -- The next read without error reports success and no code
                    Addr_v := resize(x"0100", AxiAddrWidth_g);
                    Data_v := resize(x"40", UserDataWidth_g);
                    pushAxiRead(net, Addr_v, Data_v, AxiBytes_c);
                    pushCommand(net, RdCmdMaster_c, X"0100", AxiBytes_c);
                    expectRdData(net, X"40", 1, AxiBytes_c/UserBytes_c);
                    expectRdResponse(RespSuccess);
                end if;
            end if;

            -- The masters never request exclusive access: EXOKAY is a failure
            if run("Read-ExOkay") then
                if ImplRead_g then
                    -- Slave
                    Addr_v := resize(x"0100", AxiAddrWidth_g);
                    Data_v := resize(x"50", UserDataWidth_g);
                    pushAxiRead(net, Addr_v, Data_v, AxiBytes_c, errBeat => 0, errCode => AxiResp_ExOkay_c);
                    -- Master
                    pushCommand(net, RdCmdMaster_c, X"0100", AxiBytes_c);
                    expectRdData(net, X"50", 1, AxiBytes_c/UserBytes_c);
                    -- Blocking
                    expectRdResponse(RespError, AxiResp_ExOkay_c);
                end if;
            end if;

            -- *** FIXED Bursts ***
            -- The data is packed from lane 0 at the AXI word of the command address (its low bits are ignored),
            -- in bursts of at most FixedMaxBeats_c beats at that word
            if run("FixedWrites") then
                if ImplWrite_g then

                    -- Aligned and unaligned command addresses
                    for Unaligned in 0 to 1 loop

                        for i in FixedSizes_c'range loop
                            Addr_v      := resize(x"0A00"+256*i+Unaligned*((2*i+1) mod AxiBytes_c), AxiAddrWidth_g);
                            Data_v      := resize(x"30"+16*i+64*Unaligned, UserDataWidth_g);
                            DataBytes_v := FixedSizes_c(i);
                            UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                            -- Slave
                            expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, fixed => true);
                            -- Master
                            pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v, CmdFixed => '1');
                            pushWrData(net, Data_v, beats => UserBeats_v);
                            -- Blocking
                            expectWrResponse(RespSuccess);
                        end loop;

                    end loop;

                end if;
            end if;

            if run("FixedReads") then
                if ImplRead_g then

                    -- Aligned and unaligned command addresses
                    for Unaligned in 0 to 1 loop

                        for i in FixedSizes_c'range loop
                            Addr_v      := resize(x"1A00"+256*i+Unaligned*((2*i+1) mod AxiBytes_c), AxiAddrWidth_g);
                            Data_v      := resize(x"40"+16*i+64*Unaligned, UserDataWidth_g);
                            DataBytes_v := FixedSizes_c(i);
                            UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                            -- Slave
                            pushAxiRead(net, Addr_v, Data_v, DataBytes_v, fixed => true);
                            -- Master
                            pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v, CmdFixed => '1');
                            -- The data checks first: the longest command does not fit into the data FIFO
                            expectRdData(net, Data_v, beats => UserBeats_v, lastBytes => DataBytes_v mod UserBytes_c);
                            -- Blocking
                            expectRdResponse(RespSuccess);
                        end loop;

                    end loop;

                end if;
            end if;

            -- INCR, FIXED (two bursts), INCR back to back: the burst type and the alignment belong to their command
            if run("FixedIncr-PipelinedWrites") then
                if ImplWrite_g then

                    for i in 0 to 2 loop
                        Addr_v      := resize(x"08FF"+i, AxiAddrWidth_g);
                        Data_v      := resize(x"10"+16*i, UserDataWidth_g);
                        DataBytes_v := choose(i = 1, (FixedMaxBeats_c+1)*AxiBytes_c+3, 2*AxiBytes_c);
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, fixed => (i = 1));
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v, CmdFixed => choose(i = 1, '1', '0'));
                        pushWrData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Expect the 3 responses
                    for i in 0 to 2 loop
                        expectWrResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            if run("FixedIncr-PipelinedReads") then
                if ImplRead_g then

                    for i in 0 to 2 loop
                        Addr_v      := resize(x"08FF"+i, AxiAddrWidth_g);
                        Data_v      := resize(x"10"+16*i, UserDataWidth_g);
                        DataBytes_v := choose(i = 1, (FixedMaxBeats_c+1)*AxiBytes_c+3, 2*AxiBytes_c);
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        pushAxiRead(net, Addr_v, Data_v, DataBytes_v, fixed => (i = 1));
                        -- Master
                        pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v, CmdFixed => choose(i = 1, '1', '0'));
                        expectRdData(net, Data_v, beats => UserBeats_v, lastBytes => DataBytes_v mod UserBytes_c);
                    end loop;

                    -- Expect all responses
                    for i in 0 to 2 loop
                        expectRdResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            -- Error response of the second FIXED burst
            if run("FixedWrite-SlvErr") then
                if ImplWrite_g then
                    Addr_v      := resize(x"0C03", AxiAddrWidth_g);
                    Data_v      := resize(x"60", UserDataWidth_g);
                    DataBytes_v := (FixedMaxBeats_c+1)*AxiBytes_c;
                    UserBeats_v := DataBytes_v/UserBytes_c;
                    -- Slave
                    expectAxiWrite(net, Addr_v, Data_v, DataBytes_v,
                                   errBurst => 1, errCode => AxiResp_SlvErr_c, fixed => true);
                    -- Master
                    pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v, CmdFixed => '1');
                    pushWrData(net, Data_v, beats => UserBeats_v);
                    -- Blocking
                    expectWrResponse(RespError, AxiResp_SlvErr_c);
                end if;
            end if;

            if run("FixedRead-SlvErr") then
                if ImplRead_g then
                    Addr_v      := resize(x"0C03", AxiAddrWidth_g);
                    Data_v      := resize(x"70", UserDataWidth_g);
                    DataBytes_v := (FixedMaxBeats_c+1)*AxiBytes_c;
                    UserBeats_v := DataBytes_v/UserBytes_c;
                    -- Slave
                    pushAxiRead(net, Addr_v, Data_v, DataBytes_v,
                                errBeat => FixedMaxBeats_c, errCode => AxiResp_SlvErr_c, fixed => true);
                    -- Master
                    pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v, CmdFixed => '1');
                    expectRdData(net, Data_v, beats => UserBeats_v, lastBytes => DataBytes_v mod UserBytes_c);
                    -- Blocking
                    expectRdResponse(RespError, AxiResp_SlvErr_c);
                end if;
            end if;

            -- *** Back-to-back commands whose last AXI word only flushes the residual bytes ***
            -- Two bytes from the last byte of an AXI word touch two AXI words but fill at most one user word: the
            -- second AXI word carries the residual byte only. The data of the next command already wait when the
            -- residual byte is flushed, and an aligned command follows the last one.
            if run("BackToBackFlushWrites") then
                if ImplWrite_g then

                    for i in 0 to 3 loop
                        if i < 3 then
                            Addr_v      := resize(x"0A00"+i*4*AxiBytes_c+AxiBytes_c-1, AxiAddrWidth_g);
                            DataBytes_v := 2;
                        else
                            Addr_v      := resize(x"0A00"+i*4*AxiBytes_c, AxiAddrWidth_g);
                            DataBytes_v := 2*AxiBytes_c;
                        end if;
                        Data_v      := resize(x"40"+16*i, UserDataWidth_g);
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        expectAxiWrite(net, Addr_v, Data_v, DataBytes_v);
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v);
                        pushWrData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Blocking
                    for i in 0 to 3 loop
                        expectWrResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            if run("BackToBackFlushReads") then
                if ImplRead_g then

                    for i in 0 to 3 loop
                        if i < 3 then
                            Addr_v      := resize(x"1A00"+i*4*AxiBytes_c+AxiBytes_c-1, AxiAddrWidth_g);
                            DataBytes_v := 2;
                        else
                            Addr_v      := resize(x"1A00"+i*4*AxiBytes_c, AxiAddrWidth_g);
                            DataBytes_v := 2*AxiBytes_c;
                        end if;
                        Data_v      := resize(x"50"+16*i, UserDataWidth_g);
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        pushAxiRead(net, Addr_v, Data_v, DataBytes_v);
                        -- Master
                        pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v);
                        expectRdData(net, Data_v, beats => UserBeats_v, lastBytes => DataBytes_v mod UserBytes_c);
                    end loop;

                    -- Blocking
                    for i in 0 to 3 loop
                        expectRdResponse(RespSuccess);
                    end loop;

                end if;
            end if;

            -- *** An error response inside a series of back-to-back commands ***
            -- The responses keep the command order: only the middle command fails
            if run("ErrorInSeriesWrites") then
                if ImplWrite_g then

                    for i in 0 to 2 loop
                        Addr_v      := resize(x"0C00"+i*4*AxiBytes_c, AxiAddrWidth_g);
                        Data_v      := resize(x"60"+16*i, UserDataWidth_g);
                        DataBytes_v := 2*AxiBytes_c;
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        expectAxiWrite(net, Addr_v, Data_v, DataBytes_v, errBurst => choose(i = 1, 0, -1));
                        -- Master
                        pushCommand(net, WrCmdMaster_c, Addr_v, DataBytes_v);
                        pushWrData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Blocking
                    expectWrResponse(RespSuccess);
                    expectWrResponse(RespError, AxiResp_SlvErr_c);
                    expectWrResponse(RespSuccess);
                end if;
            end if;

            if run("ErrorInSeriesReads") then
                if ImplRead_g then

                    for i in 0 to 2 loop
                        Addr_v      := resize(x"1C00"+i*4*AxiBytes_c, AxiAddrWidth_g);
                        Data_v      := resize(x"70"+16*i, UserDataWidth_g);
                        DataBytes_v := 2*AxiBytes_c;
                        UserBeats_v := (DataBytes_v+UserBytes_c-1)/UserBytes_c;
                        -- Slave
                        pushAxiRead(net, Addr_v, Data_v, DataBytes_v, errBeat => choose(i = 1, 0, -1));
                        -- Master
                        pushCommand(net, RdCmdMaster_c, Addr_v, DataBytes_v);
                        expectRdData(net, Data_v, beats => UserBeats_v);
                    end loop;

                    -- Blocking
                    expectRdResponse(RespSuccess);
                    expectRdResponse(RespError, AxiResp_SlvErr_c);
                    expectRdResponse(RespSuccess);
                end if;
            end if;

            -- Wait for idle
            wait_until_idle(net, as_sync(AxiSlave_c));
            wait_until_idle(net, as_sync(RdDataSlave_c));
            wait_until_idle(net, as_sync(WrCmdMaster_c));
            wait_until_idle(net, as_sync(RdCmdMaster_c));
            wait_until_idle(net, as_sync(WrDataMaster_c));
            wait for 1 us;

        end loop;

        -- TB done
        test_runner_cleanup(runner);
    end process;

    -----------------------------------------------------------------------------------------------
    -- Response code checker: "00" outside the error pulses (after the first reset)
    -----------------------------------------------------------------------------------------------
    p_errresp : process (Clk) is
        variable WasReset_v : boolean := false;
    begin
        if rising_edge(Clk) then
            if Rst = '1' then
                WasReset_v := true;
            elsif WasReset_v then
                if ImplWrite_g and Wr_Error /= '1' then
                    check_equal(Wr_ErrorResp, AxiResp_Okay_c, "Wr_ErrorResp outside Wr_Error");
                end if;
                if ImplRead_g and Rd_Error /= '1' then
                    check_equal(Rd_ErrorResp, AxiResp_Okay_c, "Rd_ErrorResp outside Rd_Error");
                end if;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- User write beats taken since the reset
    -----------------------------------------------------------------------------------------------
    p_wrbeats : process (Clk) is
    begin
        if rising_edge(Clk) then
            if Rst = '1' then
                WrBeatCnt <= 0;
            elsif Wr_Valid = '1' and Wr_Ready = '1' then
                WrBeatCnt <= WrBeatCnt + 1;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------------------------------
    -- Clock
    -----------------------------------------------------------------------------------------------
    Clk <= not Clk after 0.5*Clk_Period_c;

    -----------------------------------------------------------------------------------------------
    -- DUT
    -----------------------------------------------------------------------------------------------
    i_dut : entity olo.osh_axi_master_full
        generic map (
            AxiAddrWidth_g              => AxiAddrWidth_g,
            AxiDataWidth_g              => AxiDataWidth_g,
            AxiMaxBeats_g               => AxiMaxBeats_g,
            AxiMaxOpenTransactions_g    => AxiMaxOpenTransactions_c,
            -- User Configuration
            UserTransactionSizeBits_g   => UserTransactionSizeBits_g,
            DataFifoDepth_g             => DataFifoDepth_c,
            UserDAtaWidth_g             => UserDataWidth_g,
            ImplRead_g                  => ImplRead_g,
            ImplWrite_g                 => ImplWrite_g,
            RamBehavior_g               => RamBehavior_g
        )
        port map (
            -- Control Signals
            Clk            => Clk,
            Rst            => Rst,
            -- User Command Interface
            CmdWr_Addr     => CmdWr_Addr,
            CmdWr_Size     => CmdWr_Size,
            CmdWr_LowLat   => CmdWr_LowLat,
            CmdWr_Fixed    => CmdWr_Fixed,
            CmdWr_Valid    => CmdWr_Valid,
            CmdWr_Ready    => CmdWr_Ready,
            -- User Command Interface
            CmdRd_Addr     => CmdRd_Addr,
            CmdRd_Size     => CmdRd_Size,
            CmdRd_LowLat   => CmdRd_LowLat,
            CmdRd_Fixed    => CmdRd_Fixed,
            CmdRd_Valid    => CmdRd_Valid,
            CmdRd_Ready    => CmdRd_Ready,
            -- Write Data
            Wr_Data        => Wr_Data,
            Wr_Valid       => Wr_Valid,
            Wr_Ready       => Wr_Ready,
            -- Read Data
            Rd_Data        => Rd_Data,
            Rd_Valid       => Rd_Valid,
            Rd_Ready       => Rd_Ready,
            Rd_Last        => Rd_Last,
            -- Response
            Wr_Done        => Wr_Done,
            Wr_Error       => Wr_Error,
            Wr_ErrorResp   => Wr_ErrorResp,
            Rd_Done        => Rd_Done,
            Rd_Error       => Rd_Error,
            Rd_ErrorResp   => Rd_ErrorResp,
            -- AXI Address Write Channel
            M_Axi_AwAddr   => AxiMs.aw_addr,
            M_Axi_AwValid  => AxiMs.aw_valid,
            M_Axi_AwReady  => AxiSm.aw_ready,
            M_Axi_AwLen    => AxiMs.aw_len,
            M_Axi_AwSize   => AxiMs.aw_size,
            M_Axi_AwBurst  => AxiMs.aw_burst,
            M_Axi_AwLock   => AxiMs.aw_lock,
            M_Axi_AwCache  => AxiMs.aw_cache,
            M_Axi_AwProt   => AxiMs.aw_prot,
            -- AXI Write Data Channel
            M_Axi_WData    => AxiMs.w_data,
            M_Axi_WStrb    => AxiMs.w_strb,
            M_Axi_WValid   => AxiMs.w_valid,
            M_Axi_WReady   => AxiSm.w_ready,
            M_Axi_WLast    => AxiMs.w_last,
            -- AXI Write Response Channel
            M_Axi_BResp    => AxiSm.b_resp,
            M_Axi_BValid   => AxiSm.b_valid,
            M_Axi_BReady   => AxiMs.b_ready,
            -- AXI Read Address Channel
            M_Axi_ArAddr   => AxiMs.ar_addr,
            M_Axi_ArValid  => AxiMs.ar_valid,
            M_Axi_ArReady  => AxiSm.ar_ready,
            M_Axi_ArLen    => AxiMs.ar_len,
            M_Axi_ArSize   => AxiMs.ar_size,
            M_Axi_ArBurst  => AxiMs.ar_burst,
            M_Axi_ArLock   => AxiMs.ar_lock,
            M_Axi_ArCache  => AxiMs.ar_cache,
            M_Axi_ArProt   => AxiMs.ar_prot,
            -- AXI Read Data Channel
            M_Axi_RData    => AxiSm.r_data,
            M_Axi_RValid   => AxiSm.r_valid,
            M_Axi_RReady   => AxiMs.r_ready,
            M_Axi_RResp    => AxiSm.r_resp,
            M_Axi_RLast    => AxiSm.r_last
        );

    -----------------------------------------------------------------------------------------------
    -- Verification Components
    -----------------------------------------------------------------------------------------------
    i_slave_vc : entity work.olo_test_axi_slave_vc
        generic map (
            Instance => AxiSlave_c
        )
        port map (
            Clk    => Clk,
            Axi_Ms => AxiMs,
            Axi_Sm => AxiSm
        );

    vc_rd_data : entity vunit_lib.axi_stream_slave
        generic map (
            Slave => RdDataSlave_c
        )
        port map (
            AClk   => Clk,
            TValid => Rd_Valid,
            TReady => Rd_Ready,
            TData  => Rd_Data,
            TLast  => Rd_Last
        );

    -- Valid takes the same delta cycle as the command fields (the stream master drives 'X' while not valid)
    b_wr_cmd : block is
        signal TValidLocal : std_logic;
        signal TDataLocal  : std_logic_vector(CmdFixed_c downto 0);
    begin

        vc_wr_cmd : entity vunit_lib.axi_stream_master
            generic map (
                Master => WrCmdMaster_c
            )
            port map (
                AClk   => Clk,
                TValid => TValidLocal,
                TReady => CmdWr_Ready,
                TData  => TDataLocal
            );

        CmdWr_Valid  <= TValidLocal;
        CmdWr_Addr   <= TDataLocal(CmdAddrRange_c);
        CmdWr_Size   <= TDataLocal(CmdSizeRange_c);
        CmdWr_LowLat <= TDataLocal(CmdLowLat_c);
        CmdWr_Fixed  <= TDataLocal(CmdFixed_c);
    end block;

    b_rd_cmd : block is
        signal TValidLocal : std_logic;
        signal TDataLocal  : std_logic_vector(CmdFixed_c downto 0);
    begin

        vc_rd_cmd : entity vunit_lib.axi_stream_master
            generic map (
                Master => RdCmdMaster_c
            )
            port map (
                Aclk   => Clk,
                TValid => TValidLocal,
                TReady => CmdRd_Ready,
                TData  => TDataLocal
            );

        CmdRd_Valid  <= TValidLocal;
        CmdRd_Addr   <= TDataLocal(CmdAddrRange_c);
        CmdRd_Size   <= TDataLocal(CmdSizeRange_c);
        CmdRd_LowLat <= TDataLocal(CmdLowLat_c);
        CmdRd_Fixed  <= TDataLocal(CmdFixed_c);
    end block;

    b_wr_data : block is
    begin

        vc_wr_data : entity vunit_lib.axi_stream_master
            generic map (
                Master => WrDataMaster_c
            )
            port map (
                AClk   => Clk,
                TValid => Wr_Valid,
                TReady => Wr_Ready,
                TData  => Wr_Data
            );

    end block;

end architecture;
