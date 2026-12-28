#Automatically load all constraints
namespace eval olo_base_constraints_amd {

	variable fileLoc [file normalize [file dirname [info script]]]

	puts "OLO LOAD read_xdc for base"

	read_xdc -quiet -ref olo_base_cc_reset $fileLoc/olo_base_cc_reset.tcl -unmanaged
	read_xdc -quiet -ref olo_base_cc_bits $fileLoc/olo_base_cc_bits.tcl -unmanaged
	read_xdc -quiet -ref olo_base_cc_simple $fileLoc/olo_base_cc_simple.tcl -unmanaged
	read_xdc -quiet -ref olo_base_reset_gen $fileLoc/olo_base_reset_gen.tcl -unmanaged
	read_xdc -quiet -ref olo_base_ram_sdp $fileLoc/olo_base_ram_sdp.tcl -unmanaged
	read_xdc -quiet -ref osh_base_cc_reset_core $fileLoc/osh_base_cc_reset_core.tcl -unmanaged
	read_xdc -quiet -ref osh_base_cc_bits_core $fileLoc/osh_base_cc_bits_core.tcl -unmanaged
	read_xdc -quiet -ref osh_base_cc_simple_core $fileLoc/osh_base_cc_simple_core.tcl -unmanaged
	read_xdc -quiet -ref osh_base_reset_gen_core $fileLoc/osh_base_reset_gen_core.tcl -unmanaged
	read_xdc -quiet -ref osh_base_ram_sdp_core $fileLoc/osh_base_ram_sdp_core.tcl -unmanaged

	set_property used_in_synthesis false [get_files $fileLoc/olo_base_cc_reset.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/olo_base_cc_bits.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/olo_base_cc_simple.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/olo_base_reset_gen.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/olo_base_ram_sdp.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/osh_base_cc_reset_core.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/osh_base_cc_bits_core.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/osh_base_cc_simple_core.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/osh_base_reset_gen_core.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/osh_base_ram_sdp_core.tcl]

	set_property PROCESSING_ORDER LATE [get_files $fileLoc/olo_base_cc_reset.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/olo_base_cc_bits.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/olo_base_cc_simple.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/olo_base_reset_gen.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/olo_base_ram_sdp.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_base_cc_reset_core.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_base_cc_bits_core.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_base_cc_simple_core.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_base_reset_gen_core.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_base_ram_sdp_core.tcl]

	set_msg_config -id {Designutils 20-1281} -new_severity WARNING
}

