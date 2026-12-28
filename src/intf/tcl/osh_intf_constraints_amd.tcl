#Automatically load all constraints
namespace eval osh_intf_constraints_amd {
	variable fileLoc [file normalize [file dirname [info script]]]

	puts "OLO LOAD read_xdc for intf"

	read_xdc -quiet -ref osh_intf_sync_core $fileLoc/osh_intf_sync_core.tcl -unmanaged
	read_xdc -quiet -ref osh_intf_spi_master_core $fileLoc/osh_intf_spi_master_core.tcl -unmanaged

	set_property used_in_synthesis false [get_files $fileLoc/osh_intf_sync_core.tcl]
	set_property used_in_synthesis false [get_files $fileLoc/osh_intf_spi_master_core.tcl]

	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_intf_sync_core.tcl]
	set_property PROCESSING_ORDER LATE [get_files $fileLoc/osh_intf_spi_master_core.tcl]

	set_msg_config -id {Designutils 20-1281} -new_severity WARNING
}

